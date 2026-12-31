package com.gentleai.r1plus.android

import android.app.Application
import android.content.ContentValues
import android.content.Intent
import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.net.ConnectivityManager
import android.net.NetworkRequest
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.core.content.ContextCompat
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.io.FileOutputStream
import java.net.Socket
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import kotlin.concurrent.thread

enum class R1Tab { RIDE, LIBRARY, DEVICE, MORE }

data class LocalMedia(val file: File, val title: String, val timestamp: Long, val isVideo: Boolean)

sealed class DownloadUi {
    data class Downloading(val progress: Double?) : DownloadUi()
    data class Failed(val message: String) : DownloadUi()
}

data class SafeSetting(
    val id: Long, val title: String, val value: String, val options: List<String>,
    val pending: String? = null, val pendingOutcome: String? = null, val failed: Boolean = false,
    val descriptor: SettingDescriptor
)

data class MusicUi(
    val available: Boolean = false, val title: String = "", val artist: String = "", val album: String = "",
    val artwork: Bitmap? = null, val playing: Boolean = false, val enabled: Boolean = false,
    val durationMs: Long = 0, val positionMs: Long = 0
)

data class PlaybackUi(
    val title: String = "", val frame: ByteArray? = null, val paused: Boolean = false,
    val bufferedSeconds: Double = 0.0, val positionSeconds: Double = 0.0,
    val ended: Boolean = false, val error: String? = null, val loading: Boolean = false
)

class R1App private constructor(private val app: Application) {
    companion object {
        lateinit var instance: R1App private set
        fun init(app: Application) {
            if (!::instance.isInitialized) instance = R1App(app)
        }
        fun get(): R1App = instance
        fun tabTitle(tab: R1Tab) = when (tab) { R1Tab.RIDE -> "Ruta"; R1Tab.LIBRARY -> "Biblioteca"; R1Tab.DEVICE -> "Dispositivo"; R1Tab.MORE -> "Más" }
    }

    private val prefs = app.getSharedPreferences("r1plus", Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val cameraMutex = Mutex()
    private val client = R1Client()
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())

    val tab = MutableStateFlow(R1Tab.RIDE)
    val connected = MutableStateFlow(false)
    val connecting = MutableStateFlow(false)
    val connectionMessage = MutableStateFlow("Sin conexión")
    val bluetoothConnected = MutableStateFlow(false)
    val previewFrame = MutableStateFlow<ByteArray?>(null)
    val previewLive = MutableStateFlow(false)
    val previewError = MutableStateFlow<String?>(null)
    val settings = MutableStateFlow<List<SafeSetting>>(emptyList())
    val settingsLoading = MutableStateFlow(false)
    val settingsMessage = MutableStateFlow<String?>(null)
    val diagnostics = MutableStateFlow<List<Pair<String, String>>>(emptyList())
    val remoteItems = MutableStateFlow<List<RemoteItem>>(emptyList())
    val localItems = MutableStateFlow<List<LocalMedia>>(emptyList())
    val thumbnails = MutableStateFlow<Map<Int, ByteArray>>(emptyMap())
    val localThumbs = MutableStateFlow<Map<String, ByteArray>>(emptyMap())
    val downloads = MutableStateFlow<Map<String, DownloadUi>>(emptyMap())
    val libraryLoading = MutableStateFlow(false)
    val libraryMessage = MutableStateFlow<String?>(null)
    val cardCapacityGB = MutableStateFlow(prefs.getInt("capacity_gb", 64))
    val libraryColumns = MutableStateFlow(prefs.getInt("library_columns", 5))
    val cameraClockSyncedAt = MutableStateFlow<Long?>(null)
    val cameraClockSyncFailed = MutableStateFlow(false)
    val cardAlert = MutableStateFlow<String?>(null)
    val wifiState = MutableStateFlow("Wi-Fi manual: Freedconn")
    val playback = MutableStateFlow<PlaybackUi?>(null)
    val music = MutableStateFlow(MusicUi())
    val toast = MutableStateFlow<String?>(null)

    val mediaDir: File = File(app.filesDir, "media").apply { mkdirs() }
    val thumbDir: File = File(app.cacheDir, "thumbs").apply { mkdirs() }

    private var previewJob: Job? = null
    private var previewSession: RtspSession? = null
    private var playbackJob: Job? = null
    private var playbackSession: RtspSession? = null
    private var playbackHeld: PersistentGpSocket? = null
    private var playbackFrames = mutableListOf<Pair<Long, ByteArray>>()
    private var playbackIndex = 0
    private var playbackPausedState = false
    private var playbackEnded = false
    private var playbackItem: RemoteItem? = null
    private var playbackPendingSeekTs: Long? = null
    private var playbackBaseTs = 0L

    private val downloadQueue = ArrayDeque<RemoteItem>()
    private var downloadMutex = Mutex()
    private var wifiCallback: ConnectivityManager.NetworkCallback? = null
    private var audioManager: AudioManager? = null

    init {
        refreshLocal()
        setupBluetoothMonitor()
        loadCachedRemote()
        scope.launch {
            delay(500)
            connect()
        }
        scope.launch {
            while (isActive) {
                refreshMusicSession()
                delay(1500)
            }
        }
    }

    private fun setupBluetoothMonitor() {
        try {
            val am = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            audioManager = am
            fun evaluate() {
                val devices = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                bluetoothConnected.value = devices.any {
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP || it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                        (Build.VERSION.SDK_INT >= 31 && it.type == AudioDeviceInfo.TYPE_BLE_HEADSET) ||
                        (Build.VERSION.SDK_INT >= 31 && it.type == AudioDeviceInfo.TYPE_BLE_SPEAKER)
                }
            }
            evaluate()
            am.registerAudioDeviceCallback(object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) { evaluate() }
                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) { evaluate() }
            }, mainHandler)
        } catch (_: Exception) {}
    }

    private fun loadCachedRemote() {
        try {
            val file = File(app.filesDir, "remote_listing.json")
            if (!file.exists()) return
            val arr = org.json.JSONArray(file.readText())
            val list = mutableListOf<RemoteItem>()
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                list.add(RemoteItem(o.getInt("listingIndex"), o.getInt("fileNum"), o.getInt("kind"), o.getString("name"), o.getLong("timestamp"), o.getLong("sizeBytes"), o.getBoolean("isVideo")))
            }
            if (remoteItems.value.isEmpty()) remoteItems.value = list
        } catch (_: Exception) {}
    }

    private fun saveRemoteCache() {
        try {
            val arr = org.json.JSONArray()
            remoteItems.value.forEach { item ->
                arr.put(org.json.JSONObject().apply {
                    put("listingIndex", item.listingIndex); put("fileNum", item.fileNum); put("kind", item.kind)
                    put("name", item.name); put("timestamp", item.timestamp); put("sizeBytes", item.sizeBytes); put("isVideo", item.isVideo)
                })
            }
            File(app.filesDir, "remote_listing.json").writeText(arr.toString())
        } catch (_: Exception) {}
    }

    fun refreshLocal() {
        val files = mediaDir.listFiles { f -> f.isFile && !f.name.startsWith(".") && LocalMediaKind.of(f.extension) != null } ?: emptyArray()
        localItems.value = files.map { f ->
            val ts = f.lastModified()
            LocalMedia(f, dateTitle(ts), ts, LocalMediaKind.of(f.extension) == "video")
        }.sortedByDescending { it.timestamp }
        scope.launch {
            val map = localThumbs.value.toMutableMap()
            for (f in files) {
                if (map.containsKey(f.absolutePath)) continue
                val bytes = try {
                    if (LocalMediaKind.of(f.extension) == "image") f.readBytes()
                    else {
                        val r = android.media.MediaMetadataRetriever()
                        try {
                            r.setDataSource(f.absolutePath)
                            val bmp = r.getFrameAtTime(0, android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                            if (bmp != null) {
                                val out = java.io.ByteArrayOutputStream()
                                bmp.compress(Bitmap.CompressFormat.JPEG, 80, out)
                                out.toByteArray()
                            } else null
                        } finally { try { r.release() } catch (_: Exception) {} }
                    }
                } catch (_: Exception) { null }
                if (bytes != null) { map[f.absolutePath] = bytes; localThumbs.value = map.toMap() }
            }
            localThumbs.value = map
        }
    }

    private fun normalizeItems(items: List<RemoteItem>): List<RemoteItem> {
        if (items.isEmpty()) return items
        val newestRaw = items.maxOf { it.timestamp }
        val now = System.currentTimeMillis()
        val hasOffset = prefs.contains("camera_clock_offset")
        var offset = prefs.getLong("camera_clock_offset", 0L)
        val lastRaw = if (prefs.contains("camera_last_raw_newest")) prefs.getLong("camera_last_raw_newest", 0L) else null
        if (kotlin.math.abs(now - newestRaw) <= 24L * 60 * 60 * 1000) {
            offset = 0L
        } else if (!hasOffset) {
            offset = now - newestRaw
        } else if (lastRaw != null && newestRaw < lastRaw - 3600_000L && newestRaw < now - 24L * 60 * 60 * 1000) {
            offset = now - newestRaw
        }
        prefs.edit().putLong("camera_clock_offset", offset).putLong("camera_last_raw_newest", newestRaw).apply()
        if (kotlin.math.abs(offset) <= 1L) return items
        return items.map { it.copy(timestamp = it.timestamp + offset) }
    }

    fun dateTitle(ts: Long): String = SimpleDateFormat("d MMM yyyy, HH:mm", Locale.getDefault()).format(Date(ts))

    fun connect() {
        if (connecting.value) return
        connecting.value = true
        connectionMessage.value = "Conectando"
        scope.launch {
            try {
                val status = cameraMutex.withLock { client.status() }
                cameraMutex.withLock {
                    client.setMode(0)
                    try { client.restartStreaming() } catch (_: Exception) {}
                }
                connected.value = true
                connectionMessage.value = "Conectado"
                libraryMessage.value = null
                val clockOk = cameraMutex.withLock { client.syncClock() }
                cameraClockSyncedAt.value = if (clockOk) System.currentTimeMillis() else null
                cameraClockSyncFailed.value = !clockOk
                loadSettings()
                if (tab.value == R1Tab.LIBRARY) loadLibrary()
                if (tab.value == R1Tab.RIDE) startPreviewIfAllowed()
                applyPendingSettings()
            } catch (e: Exception) {
                connected.value = false
                connectionMessage.value = "Sin conexión"
                if (settings.value.isEmpty()) loadSettings()
            } finally {
                connecting.value = false
            }
        }
    }

    fun refreshDevice() { connect() }

    fun setTab(newTab: R1Tab) {
        if (tab.value == newTab) return
        tab.value = newTab
        if (newTab != R1Tab.RIDE) stopPreview()
        when (newTab) {
            R1Tab.RIDE -> startPreviewIfAllowed()
            R1Tab.LIBRARY -> loadLibrary()
            else -> {}
        }
    }

    fun startPreview() { startPreviewIfAllowed(manual = true) }

    private fun startPreviewIfAllowed(manual: Boolean = false) {
        if (tab.value != R1Tab.RIDE) return
        if (hasActiveDownloads()) {
            if (manual) toast.value = "Descarga en curso. La vista previa se reanudará al terminar."
            return
        }
        if (!connected.value) return
        if (previewLive.value || previewJob?.isActive == true) return
        previewError.value = null
        previewLive.value = true
        previewJob = scope.launch {
            val session = RtspSession()
            previewSession = session
            try {
                session.start()
                val assembler = RtpJpegAssembler()
                while (isActive) {
                    val frame = session.nextFrame(assembler, 10000)
                    previewFrame.value = frame.jpeg
                }
            } catch (e: Exception) {
                if (isActive) previewError.value = e.message ?: "Vista previa no disponible"
            } finally {
                previewLive.value = false
                session.stop()
                if (previewSession === session) previewSession = null
            }
        }
    }

    fun stopPreview() {
        previewJob?.cancel(); previewJob = null
        previewSession?.stop(); previewSession = null
        previewLive.value = false
    }

    private fun hasActiveDownloads() = downloads.value.isNotEmpty()

    fun loadLibrary() {
        if (libraryLoading.value) return
        refreshLocal()
        if (!connected.value) {
            libraryMessage.value = null
            return
        }
        if (hasActiveDownloads()) {
            libraryMessage.value = "Descarga en curso. La lista se actualizará al terminar."
            return
        }
        libraryLoading.value = true
        libraryMessage.value = null
        scope.launch {
            try {
                val items = normalizeItems(cameraMutex.withLock { client.readListing() })
                remoteItems.value = items
                saveRemoteCache()
                libraryMessage.value = null
                requestVisibleThumbnails(items)
            } catch (e: Exception) {
                libraryMessage.value = "No se pudo leer la tarjeta: ${e.message ?: "error"}"
            } finally {
                libraryLoading.value = false
                if (tab.value == R1Tab.RIDE) startPreviewIfAllowed()
            }
        }
    }

    fun retryLibrary() { loadLibrary() }

    private fun requestVisibleThumbnails(items: List<RemoteItem>) {
        scope.launch {
            for (item in items.take(48)) {
                if (thumbnails.value.containsKey(item.listingIndex)) continue
                if (hasActiveDownloads()) break
                val cached = File(thumbDir, "thumb_${item.fileNum}.jpg")
                if (cached.exists()) {
                    thumbnails.value = thumbnails.value + (item.listingIndex to cached.readBytes())
                    continue
                }
                if (!connected.value) break
                val bytes = cameraMutex.withLock { client.thumbnail(item.fileNum) }
                if (bytes != null) {
                    cached.writeBytes(bytes)
                    thumbnails.value = thumbnails.value + (item.listingIndex to bytes)
                }
                delay(120)
            }
        }
    }

    fun loadSettings() {
        if (settingsLoading.value) return
        if (hasActiveDownloads()) {
            settingsMessage.value = "Descarga en curso. Los ajustes se actualizarán al terminar."
            return
        }
        settingsLoading.value = true
        settingsMessage.value = null
        val fallback = try {
            MenuParser.parse(app.assets.open("CameraMenu.xml").readBytes())
        } catch (_: Exception) { emptyList() }
        val fallbackExposed = SettingPolicy.expose(fallback)
        if (settings.value.isEmpty() && fallbackExposed.isNotEmpty()) {
            settings.value = fallbackExposed.map { setting ->
                val desc = SettingPolicy.descriptors.first { it.id == setting.id }
                SafeSetting(setting.id, setting.name, "Leyendo…", setting.allowedValues, descriptor = desc)
            }
        }
        scope.launch {
            val parsed = try {
                if (connected.value) cameraMutex.withLock { MenuParser.parse(client.menu()) } else fallback
            } catch (_: Exception) { fallback }
            val exposed = SettingPolicy.expose(parsed.ifEmpty { fallback })
            val pending = pendingSettings()
            val result = mutableListOf<SafeSetting>()
            for (setting in exposed) {
                val desc = SettingPolicy.descriptors.first { it.id == setting.id }
                var value = "Error de lectura"
                var failed = true
                if (connected.value) {
                    try {
                        val bytes = cameraMutex.withLock { client.readSetting(setting.id, 1500) }
                        value = setting.displayValue(bytes)
                        failed = false
                    } catch (_: Exception) { failed = true }
                } else {
                    value = "—"; failed = false
                }
                val p = pending[setting.id]
                result.add(SafeSetting(setting.id, setting.name, value, setting.allowedValues, p, null, failed, desc))
            }
            settings.value = result
            settingsLoading.value = false
        }
    }

    private fun pendingSettings(): Map<Long, String> {
        val map = mutableMapOf<Long, String>()
        val raw = prefs.getString("pending_settings", "{}") ?: "{}"
        try {
            val obj = org.json.JSONObject(raw)
            obj.keys().forEach { k -> map[k.toLong()] = obj.getString(k) }
        } catch (_: Exception) {}
        return map
    }

    private fun savePending(map: Map<Long, String>) {
        val obj = org.json.JSONObject()
        map.forEach { (k, v) -> obj.put(k.toString(), v) }
        prefs.edit().putString("pending_settings", obj.toString()).apply()
    }

    fun selectSetting(id: Long, visibleName: String) {
        val current = settings.value.firstOrNull { it.id == id } ?: return
        if (!SettingPolicy.writableIds.contains(id)) return
        val map = pendingSettings().toMutableMap()
        if (visibleName == current.value) map.remove(id) else map[id] = visibleName
        savePending(map)
        settings.value = settings.value.map {
            if (it.id == id) it.copy(pending = map[id], pendingOutcome = if (map[id] != null) "Pendiente" else null) else it
        }
    }

    fun applyPendingSettings() {
        if (!connected.value || hasActiveDownloads()) return
        val pending = pendingSettings()
        if (pending.isEmpty()) return
        scope.launch {
            val remaining = pending.toMutableMap()
            for ((id, desired) in pending) {
                if (!SettingPolicy.writableIds.contains(id)) { remaining.remove(id); continue }
                try {
                    val fallback = SettingPolicy.expose(MenuParser.parse(app.assets.open("CameraMenu.xml").readBytes())).firstOrNull { it.id == id }
                    val wire = fallback?.wireValue(desired) ?: desired.toByteArray()
                    cameraMutex.withLock {
                        val before = client.readSetting(id, 2000)
                        client.writeSetting(id, wire)
                        Thread.sleep(150)
                        val after = client.readSetting(id, 2000)
                        val readBack = fallback?.displayValue(after)
                        if (after.contentEquals(wire) || readBack == desired) {
                            remaining.remove(id)
                            settings.value = settings.value.map { if (it.id == id) it.copy(value = desired, pending = null, pendingOutcome = "Aplicado y verificado", failed = false) else it }
                        } else {
                            try { client.writeSetting(id, before) } catch (_: Exception) {}
                            settings.value = settings.value.map { if (it.id == id) it.copy(pending = null, pendingOutcome = "No se pudo aplicar; se restauró el valor") else it }
                        }
                    }
                } catch (_: Exception) {
                    settings.value = settings.value.map { if (it.id == id) it.copy(pending = null, pendingOutcome = "No se pudo aplicar; se restauró el valor") else it }
                }
            }
            savePending(remaining)
        }
    }

    fun runDiagnostics() {
        scope.launch {
            val results = mutableListOf<Pair<String, String>>()
            results.add("GPSOCKET 8081" to if (tcpReachable(8081)) "Alcanzable" else "Sin conexión")
            results.add("RTSP UDP 8080" to if (udpReachable(8080)) "Alcanzable" else "Sin conexión")
            diagnostics.value = results
        }
    }

    private fun tcpReachable(port: Int): Boolean = try {
        Socket().use { it.connect(java.net.InetSocketAddress("192.168.25.1", port), 1500); true }
    } catch (_: Exception) { false }

    private fun udpReachable(port: Int): Boolean = try {
        java.net.DatagramSocket().use { s ->
            s.connect(java.net.InetAddress.getByName("192.168.25.1"), port)
            s.send(java.net.DatagramPacket(ByteArray(8), 8)); true
        }
    } catch (_: Exception) { false }

    // ---- listing / delete / capacity ----
    fun deleteItem(item: RemoteItem) {
        if (!connected.value) { libraryMessage.value = "Conectá con R1-Plus para borrar grabaciones."; return }
        if (hasActiveDownloads()) { libraryMessage.value = "Descarga en curso. Probá al terminar."; return }
        libraryMessage.value = "Borrando grabación…"
        scope.launch {
            cameraMutex.withLock { client.deleteFiles(listOf(item.fileNum)) }
            Thread.sleep(900)
            val freshRaw = try { cameraMutex.withLock { client.readListing() } } catch (_: Exception) { null }
            val fresh = freshRaw?.let { normalizeItems(it) }
            if (fresh != null && fresh.none { it.fileNum == item.fileNum }) {
                remoteItems.value = fresh
                saveRemoteCache()
                thumbnails.value = emptyMap()
                requestVisibleThumbnails(fresh)
                File(thumbDir, "thumb_${item.fileNum}.jpg").delete()
                libraryMessage.value = "Grabación eliminada de la tarjeta"
            } else {
                libraryMessage.value = "Este firmware del R1-Plus confirma el borrado pero no elimina las grabaciones. Formateá la microSD desde el menú de la cámara."
            }
        }
    }

    fun formatCard() {
        if (!connected.value) { libraryMessage.value = "Conectá con R1-Plus para formatear la tarjeta."; return }
        if (hasActiveDownloads()) { libraryMessage.value = "Descarga en curso. Probá al terminar."; return }
        libraryMessage.value = "Formateando la tarjeta microSD… Mantené la cámara encendida."
        scope.launch {
            val ok = cameraMutex.withLock { client.formatCard() }
            if (ok) {
                val clockOk = cameraMutex.withLock { client.syncClock() }
                cameraClockSyncedAt.value = if (clockOk) System.currentTimeMillis() else null
                cameraClockSyncFailed.value = !clockOk
                remoteItems.value = emptyList()
                thumbnails.value = emptyMap()
                saveRemoteCache()
                (thumbDir.listFiles() ?: emptyArray()).forEach { it.delete() }
                libraryMessage.value = "Tarjeta microSD formateada"
            } else {
                libraryMessage.value = "No se pudo formatear la tarjeta microSD"
            }
        }
    }

    fun deleteAll() {
        if (!connected.value) { libraryMessage.value = "Conectá con R1-Plus para borrar grabaciones."; return }
        if (hasActiveDownloads()) { libraryMessage.value = "Descarga en curso. Probá al terminar."; return }
        val targets = remoteItems.value
        if (targets.isEmpty()) return
        libraryMessage.value = "Borrando grabaciones de la tarjeta…"
        scope.launch {
            val first = targets.first()
            cameraMutex.withLock { client.deleteFiles(listOf(first.fileNum)) }
            Thread.sleep(900)
            val probeRaw = try { cameraMutex.withLock { client.readListing() } } catch (_: Exception) { null }
            val probeListing = probeRaw?.let { normalizeItems(it) }
            if (probeListing == null || probeListing.any { it.fileNum == first.fileNum }) {
                libraryMessage.value = "Este firmware del R1-Plus confirma el borrado pero no elimina las grabaciones. Formateá la microSD desde el menú de la cámara."
                return@launch
            }
            val rest = targets.drop(1)
            if (rest.isNotEmpty()) {
                cameraMutex.withLock { client.deleteFiles(rest.map { it.fileNum }) }
                Thread.sleep(900)
            }
            val freshRaw = try { cameraMutex.withLock { client.readListing() } } catch (_: Exception) { null }
            val fresh = freshRaw?.let { normalizeItems(it) }
            val remaining = fresh ?: remoteItems.value.filterNot { it.fileNum == first.fileNum }
            val remainingNums = remaining.map { it.fileNum }.toSet()
            val deleted = targets.count { !remainingNums.contains(it.fileNum) }
            if (fresh != null) {
                remoteItems.value = remaining
                saveRemoteCache()
                requestVisibleThumbnails(remaining)
                for (item in targets) if (!remainingNums.contains(item.fileNum)) File(thumbDir, "thumb_${item.fileNum}.jpg").delete()
            }
            libraryMessage.value = if (deleted > 0 && fresh != null) "Se borraron $deleted grabaciones de la microSD" else "Este firmware del R1-Plus confirma el borrado pero no elimina las grabaciones. Formateá la microSD desde el menú de la cámara."
        }
    }

    fun setLibraryColumns(columns: Int) {
        libraryColumns.value = columns
        prefs.edit().putInt("library_columns", columns).apply()
    }

    fun setCapacity(gb: Int) {
        cardCapacityGB.value = gb
        prefs.edit().putInt("capacity_gb", gb).apply()
        checkCapacityAlert()
    }

    private fun checkCapacityAlert() {
        val used = remoteItems.value.sumOf { it.sizeBytes }
        val total = cardCapacityGB.value.toLong() * 1024 * 1024 * 1024
        if (total > 0 && used.toDouble() / total >= 0.95) cardAlert.value = "La microSD está al ${(used * 100 / total)}% de la capacidad de referencia (${cardCapacityGB.value} GB)."
    }

    // ---- downloads ----
    fun startDownload(item: RemoteItem) {
        if (!connected.value) { downloads.value = downloads.value + (item.id to DownloadUi.Failed("Conectá con R1-Plus para descargar.")); return }
        if (downloads.value.containsKey(item.id)) return
        downloads.value = downloads.value + (item.id to DownloadUi.Downloading(0.0))
        downloadQueue.addLast(item)
        DownloadService.enqueue(app, item)
    }

    fun cancelDownload(item: RemoteItem) {
        downloadQueue.remove(item)
        downloads.value = downloads.value - item.id
        if (!hasActiveDownloads()) {
            if (tab.value == R1Tab.RIDE) startPreviewIfAllowed()
        }
    }

    fun nextQueuedDownload(): RemoteItem? = downloadQueue.removeFirstOrNull()

    suspend fun performDownload(item: RemoteItem) {
        var temp: File? = null
        var published: File? = null
        try {
            val safeName = item.name.replace(Regex("[^A-Za-z0-9._-]"), "_")
            temp = File(mediaDir, ".download-${UUID.randomUUID()}.partial")
            val maxBytes = 2L * 1024 * 1024 * 1024
            var lastProgress = 0L
            cameraMutex.withLock {
                client.setMode(2)
                try {
                    FileOutputStream(temp).use { out ->
                        client.download(3, 5, GpCodec.u16le(item.fileNum), maxBytes, 30000) { chunk ->
                            out.write(chunk)
                            val written = out.channel.size()
                            if (written - lastProgress > 128 * 1024 || item.sizeBytes == 0L) {
                                lastProgress = written
                                val p = if (item.sizeBytes > 0) (written.toDouble() / item.sizeBytes).coerceIn(0.0, 1.0) else null
                                downloads.value = downloads.value + (item.id to DownloadUi.Downloading(p))
                            }
                        }
                    }
                } finally {
                    client.restoreRecordMode(8)
                }
            }
            if (temp.length() <= 0) throw GpProtocolError("Empty download")
            val finalFile = File(mediaDir, safeName)
            if (finalFile.exists()) {
                val alt = File(mediaDir, "${safeName.substringBeforeLast('.')}-${System.currentTimeMillis()}.${safeName.substringAfterLast('.', "MOV")}")
                published = alt
            } else published = finalFile
            try {
                java.nio.file.Files.move(temp.toPath(), published!!.toPath(), java.nio.file.StandardCopyOption.ATOMIC_MOVE)
            } catch (_: Exception) {
                temp.copyTo(published!!, overwrite = false)
                temp.delete()
            }
            published!!.setLastModified(System.currentTimeMillis())
            saveToGallery(published!!, item.isVideo)
            downloads.value = downloads.value - item.id
            remoteItems.value = remoteItems.value.filterNot { it.id == item.id }
            saveRemoteCache()
            refreshLocal()
            toast.value = "Grabación guardada en Biblioteca y Galería"
        } catch (e: Exception) {
            temp?.delete()
            downloads.value = downloads.value + (item.id to DownloadUi.Failed("Error al descargar"))
        } finally {
            if (!hasActiveDownloads() && tab.value == R1Tab.RIDE) startPreviewIfAllowed()
        }
    }

    private fun saveToGallery(file: File, isVideo: Boolean) {
        try {
            val resolver = app.contentResolver
            val collection = if (isVideo) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            val nowMs = System.currentTimeMillis()
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                put(MediaStore.MediaColumns.MIME_TYPE, if (isVideo) (if (file.extension.equals("mp4", true)) "video/mp4" else "video/quicktime") else "image/jpeg")
                put(MediaStore.MediaColumns.DATE_ADDED, (nowMs / 1000).toInt())
                put(MediaStore.MediaColumns.DATE_MODIFIED, (nowMs / 1000).toInt())
                if (isVideo) put(MediaStore.Video.VideoColumns.DATE_TAKEN, nowMs)
                else put(MediaStore.Images.ImageColumns.DATE_TAKEN, nowMs)
                if (Build.VERSION.SDK_INT >= 29) put(MediaStore.MediaColumns.RELATIVE_PATH, if (isVideo) Environment.DIRECTORY_MOVIES + "/FreedConn" else Environment.DIRECTORY_PICTURES + "/FreedConn")
            }
            val uri = resolver.insert(collection, values) ?: return
            resolver.openOutputStream(uri)?.use { out -> file.inputStream().use { it.copyTo(out) } }
            toast.value = "Guardado en Galería (${if (isVideo) "Videos" else "Fotos"}/FreedConn)"
        } catch (e: Exception) {
            toast.value = "Guardado en Biblioteca; no se pudo copiar a Galería"
        }
    }

    // ---- remote playback streaming ----
    fun startRemotePlayback(item: RemoteItem) {
        if (!connected.value || hasActiveDownloads()) { libraryMessage.value = "Descarga en curso. Probá al terminar."; return }
        stopPreview()
        stopRemotePlayback()
        playbackItem = item
        playbackFrames = mutableListOf(); playbackIndex = 0; playbackPausedState = false; playbackEnded = false; playbackPendingSeekTs = null
        playback.value = PlaybackUi(title = item.name, loading = true)
        playbackJob = scope.launch {
            try {
                cameraMutex.withLock {
                    client.setMode(2)
                    client.restartStreaming()
                }
                val session = RtspSession()
                playbackSession = session
                session.start()
                val held = PersistentGpSocket()
                playbackHeld = held
                held.exchange(3, 0, GpCodec.u16le(item.fileNum))
                val assembler = RtpJpegAssembler()
                while (isActive) {
                    val frame = session.nextFrame(assembler, 12000)
                    if (playbackBaseTs == 0L) playbackBaseTs = frame.timestamp
                    playbackFrames.add(frame.timestamp to frame.jpeg)
                    if (playbackFrames.size > 20000) {
                        val removed = playbackFrames.removeAt(0)
                        if (playbackIndex > 0) playbackIndex--
                        playbackBaseTs = playbackFrames.first().first
                    }
                    if (playbackPendingSeekTs != null) {
                        val target = playbackPendingSeekTs!!
                        val idx = playbackFrames.indexOfLast { it.first <= target }
                        if (idx >= 0) { playbackIndex = idx; playbackPendingSeekTs = null }
                    } else if (!playbackPausedState) {
                        playbackIndex = playbackFrames.lastIndex
                    }
                    updatePlaybackUi(frame.jpeg)
                }
            } catch (e: Exception) {
                if (isActive) {
                    if (playbackFrames.isNotEmpty()) playbackEnded = true
                    else playback.value = playback.value?.copy(error = "No se pudo reproducir: ${e.message}", loading = false)
                    updatePlaybackUi(playbackFrames.getOrNull(playbackIndex)?.second)
                }
            } finally {
                cleanupPlayback()
            }
        }
    }

    private fun updatePlaybackUi(latest: ByteArray?) {
        val frames = playbackFrames
        if (frames.isEmpty()) return
        val current = frames.getOrNull(playbackIndex.coerceIn(0, frames.lastIndex)) ?: frames.last()
        val base = frames.first().first
        val pos = ((current.first - base) / 90000.0)
        val buffered = ((frames.last().first - base) / 90000.0)
        playback.value = PlaybackUi(
            title = playbackItem?.name ?: "", frame = current.second, paused = playbackPausedState,
            bufferedSeconds = buffered, positionSeconds = pos, ended = playbackEnded && playbackIndex >= frames.lastIndex,
            loading = false, error = null
        )
    }

    fun togglePlaybackPause() {
        if (playbackFrames.isEmpty()) return
        playbackPausedState = !playbackPausedState
        if (!playbackPausedState) {
            if (playbackIndex >= playbackFrames.lastIndex) {
                // replay from start if ended
                playbackIndex = 0; playbackPausedState = false
            } else playbackIndex = playbackFrames.lastIndex
        }
        updatePlaybackUi(playbackFrames.getOrNull(playbackIndex)?.second)
    }

    fun seekPlayback(deltaSeconds: Double) {
        val frames = playbackFrames
        if (frames.isEmpty()) return
        val current = frames.getOrNull(playbackIndex.coerceIn(0, frames.lastIndex)) ?: return
        val targetTs = current.first + (deltaSeconds * 90000).toLong()
        val maxTs = frames.last().first
        if (targetTs > maxTs) {
            playbackPendingSeekTs = targetTs
            if (!playbackPausedState) playbackPausedState = true
            toast.value = "Esperando tramo solicitado…"
        } else {
            val idx = frames.indexOfLast { it.first <= targetTs }.coerceAtLeast(0)
            playbackIndex = idx
            updatePlaybackUi(frames[idx].second)
        }
    }

    fun savePlaybackSnapshot() {
        val data = playback.value?.frame ?: return
        try {
            val name = "capture-${SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())}.jpg"
            val f = File(mediaDir, name)
            f.writeBytes(data)
            saveToGallery(f, false)
            refreshLocal()
            toast.value = "Captura guardada en Biblioteca y Galería"
        } catch (_: Exception) { toast.value = "No se pudo guardar la captura" }
    }

    fun stopRemotePlayback() {
        val hadJob = playbackJob != null
        playbackJob?.cancel(); playbackJob = null
        if (!hadJob) scope.launch { cleanupPlayback() }
        playback.value = null
        playbackItem = null
        playbackFrames.clear(); playbackIndex = 0
    }

    private suspend fun cleanupPlayback() {
        try { playbackHeld?.exchange(3, 6, byteArrayOf((playbackItem?.extensionByte ?: 0x41).toByte())) } catch (_: Exception) {}
        playbackHeld?.close(); playbackHeld = null
        playbackSession?.stop(); playbackSession = null
        try { cameraMutex.withLock { client.restoreRecordMode(4); client.restartStreaming() } } catch (_: Exception) {}
        if (tab.value == R1Tab.RIDE) startPreviewIfAllowed()
    }

    fun deleteLocal(item: LocalMedia) {
        try {
            if (item.file.delete()) {
                localThumbs.value = localThumbs.value - item.file.absolutePath
                refreshLocal()
            }
        } catch (_: Exception) {}
    }

    // ---- Wi-Fi direct request (Android advantage) ----
    fun syncCameraClockNow() {
        if (!connected.value) { libraryMessage.value = "Conectá con R1-Plus para sincronizar el reloj de la cámara."; return }
        scope.launch {
            val ok = cameraMutex.withLock { client.syncClock() }
            cameraClockSyncedAt.value = if (ok) System.currentTimeMillis() else null
            cameraClockSyncFailed.value = !ok
            if (!ok) libraryMessage.value = "No se pudo sincronizar el reloj de la cámara."
        }
    }

    fun requestFreedconnWifi(password: String) {
        if (Build.VERSION.SDK_INT < 29) { wifiState.value = "Conectá manualmente a Freedconn en Ajustes"; return }
        try {
            val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            releaseWifiRequest()
            val specifier = WifiNetworkSpecifier.Builder().setSsid("Freedconn")
            if (password.isNotEmpty()) specifier.setWpa2Passphrase(password)
            val request = NetworkRequest.Builder().addTransportType(android.net.NetworkCapabilities.TRANSPORT_WIFI).setNetworkSpecifier(specifier.build()).build()
            wifiState.value = "Solicitando Freedconn…"
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: android.net.Network) {
                    cm.bindProcessToNetwork(network)
                    mainHandler.post { wifiState.value = "Freedconn conectado"; connect() }
                }
                override fun onUnavailable() { mainHandler.post { wifiState.value = "No se pudo conectar a Freedconn" } }
                override fun onLost(network: android.net.Network) { mainHandler.post { connected.value = false; wifiState.value = "Freedconn desconectado" } }
            }
            wifiCallback = cb
            cm.requestNetwork(request, cb)
        } catch (e: Exception) { wifiState.value = "No se pudo solicitar Wi-Fi: ${e.message}" }
    }

    fun releaseWifiRequest() {
        wifiCallback?.let {
            try { (app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).unregisterNetworkCallback(it) } catch (_: Exception) {}
        }
        wifiCallback = null
    }

    // ---- media session controller (Android analogue of Apple Music control) ----
    private fun refreshMusicSession() {
        try {
            val enabled = android.provider.Settings.Secure.getString(app.contentResolver, "enabled_notification_listeners")?.contains(app.packageName) == true
            if (!enabled) { music.value = MusicUi(enabled = false); return }
            val msm = app.getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager
            val component = android.content.ComponentName(app, MediaNotificationListener::class.java)
            val sessions = msm.getActiveSessions(component)
            val controller = sessions.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING } ?: sessions.firstOrNull()
            if (controller == null) { music.value = MusicUi(enabled = true, available = false); return }
            val md = controller.metadata
            var bmp: Bitmap? = null
            md?.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)?.let { bmp = it } ?: md?.getBitmap(MediaMetadata.METADATA_KEY_ART)?.let { bmp = it }
            mainHandler.post {
                music.value = MusicUi(
                    available = true, enabled = true,
                    title = md?.getString(MediaMetadata.METADATA_KEY_TITLE) ?: "Reproduciendo",
                    artist = md?.getString(MediaMetadata.METADATA_KEY_ARTIST) ?: "",
                    album = md?.getString(MediaMetadata.METADATA_KEY_ALBUM) ?: "",
                    artwork = bmp,
                    playing = controller.playbackState?.state == PlaybackState.STATE_PLAYING,
                    durationMs = md?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0,
                    positionMs = controller.playbackState?.position ?: 0
                )
            }
        } catch (_: Exception) { music.value = music.value.copy(enabled = settingsSecureEnabled()) }
    }

    private fun settingsSecureEnabled() = android.provider.Settings.Secure.getString(app.contentResolver, "enabled_notification_listeners")?.contains(app.packageName) == true

    fun musicCommand(cmd: String) {
        try {
            val msm = app.getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager
            val component = android.content.ComponentName(app, MediaNotificationListener::class.java)
            val sessions = msm.getActiveSessions(component)
            val controller = sessions.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING } ?: sessions.firstOrNull() ?: return
            when (cmd) {
                "play" -> if (controller.playbackState?.state == PlaybackState.STATE_PLAYING) controller.transportControls.pause() else controller.transportControls.play()
                "next" -> controller.transportControls.skipToNext()
                "prev" -> controller.transportControls.skipToPrevious()
                "seek" -> {}
                "forward" -> controller.transportControls.fastForward()
                "rewind" -> controller.transportControls.rewind()
            }
        } catch (_: Exception) {}
    }

    fun musicSeek(fraction: Float) {
        try {
            val msm = app.getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager
            val component = android.content.ComponentName(app, MediaNotificationListener::class.java)
            val controller = msm.getActiveSessions(component).firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING } ?: msm.getActiveSessions(component).firstOrNull() ?: return
            val duration = controller.metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: return
            controller.transportControls.seekTo((duration * fraction.coerceIn(0f, 1f)).toLong())
        } catch (_: Exception) {}
    }

    fun openMusicApp() {
        try {
            val intent = Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_MUSIC).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            app.startActivity(intent)
        } catch (_: Exception) {
            toast.value = "No hay una app de música predeterminada"
        }
    }

    fun openNotificationAccessSettings() {
        try {
            val intent = android.content.Intent(android.provider.Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            app.startActivity(intent)
        } catch (_: Exception) {}
    }
}

object LocalMediaKind {
    fun of(ext: String): String? = when (ext.lowercase(Locale.US)) {
        "jpg", "jpeg", "mjpeg" -> "image"
        "mov", "mp4", "m4v" -> "video"
        else -> null
    }
}

class R1Application : Application() {
    override fun onCreate() {
        super.onCreate()
        R1App.init(this)
        DownloadService.ensureChannel(this)
    }
}
