package com.gentleai.r1plus.android

import android.Manifest
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Bundle
import android.widget.VideoView
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

private object IOS {
    val blue = Color(0xFF0A84FF)
    val green = Color(0xFF30D158)
    val orange = Color(0xFFFF9F0A)
    val red = Color(0xFFFF453A)
    val indigo = Color(0xFF5E5CE6)
    val card = Color(0xFF1C1C1E)
    val card2 = Color(0xFF2C2C2E)
    val separator = Color(0xFF38383A)
    val label = Color(0xFFF2F2F7)
    val secondary = Color(0xFF98989F)
    val background = Color(0xFF000000)
    val selectedSegment = Color(0xFF636366)
    val tabBar = Color(0xFF1C1C1E)
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val launcher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { }
        val permissions = mutableListOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.POST_NOTIFICATIONS)
        if (Build.VERSION.SDK_INT >= 31) permissions.add(Manifest.permission.BLUETOOTH_CONNECT)
        if (Build.VERSION.SDK_INT >= 33) permissions.add(Manifest.permission.NEARBY_WIFI_DEVICES)
        try { launcher.launch(permissions.toTypedArray()) } catch (_: Exception) {}
        setContent { R1Theme { R1Root() } }
    }
}

@Composable
private fun R1Theme(content: @Composable () -> Unit) {
    val dark = androidx.compose.foundation.isSystemInDarkTheme()
    val scheme = if (dark) darkColorScheme(
        primary = IOS.blue, onPrimary = Color.White, secondary = IOS.green,
        background = IOS.background, surface = IOS.card, surfaceVariant = IOS.card2,
        onSurface = IOS.label, onSurfaceVariant = IOS.secondary, error = IOS.red
    ) else lightColorScheme(
        primary = IOS.blue, onPrimary = Color.White, secondary = IOS.green,
        background = Color(0xFFF2F2F7), surface = Color.White, surfaceVariant = Color(0xFFE5E5EA),
        error = IOS.red
    )
    MaterialTheme(colorScheme = scheme, content = content)
}

@Composable
private fun IosBackground() {
    val dark = androidx.compose.foundation.isSystemInDarkTheme()
    val color = if (dark) IOS.background else Color(0xFFF2F2F7)
    Box(Modifier.fillMaxSize().background(color))
}

@Composable
private fun R1Root() {
    val app = R1App.get()
    val playback by app.playback.collectAsState()
    if (playback != null) {
        PlaybackScreen(app)
        return
    }
    val tab by app.tab.collectAsState()
    Box(Modifier.fillMaxSize()) {
        IosBackground()
        when (tab) {
            R1Tab.RIDE -> RideScreen(app)
            R1Tab.LIBRARY -> LibraryScreen(app)
            R1Tab.DEVICE -> DeviceScreen(app)
            R1Tab.MORE -> MoreScreen(app)
        }
        IosTabBar(tab, Modifier.align(Alignment.BottomCenter)) { app.setTab(it) }
    }
}

@Composable
private fun IosTabBar(current: R1Tab, modifier: Modifier = Modifier, onSelect: (R1Tab) -> Unit) {
    val dark = androidx.compose.foundation.isSystemInDarkTheme()
    Row(
        modifier
            .padding(horizontal = 14.dp)
            .padding(bottom = 6.dp)
            .navigationBarsPadding()
            .fillMaxWidth()
            .height(64.dp)
            .clip(RoundedCornerShape(32.dp))
            .background(if (dark) IOS.tabBar.copy(alpha = 0.92f) else Color.White.copy(alpha = 0.92f))
            .border(0.5.dp, if (dark) Color.White.copy(alpha = 0.12f) else Color.Black.copy(alpha = 0.08f), RoundedCornerShape(32.dp))
            .padding(5.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        data class TabSpec(val tab: R1Tab, val label: String)
        listOf(
            TabSpec(R1Tab.RIDE, "Ruta"),
            TabSpec(R1Tab.LIBRARY, "Biblioteca"),
            TabSpec(R1Tab.DEVICE, "Dispositivo"),
            TabSpec(R1Tab.MORE, "Más")
        ).forEach { spec ->
            val selected = current == spec.tab
            val tint = if (selected) IOS.blue else IOS.label.copy(alpha = 0.88f)
            Column(
                Modifier.weight(1f).fillMaxHeight()
                    .clip(RoundedCornerShape(27.dp))
                    .background(if (selected) Color.White.copy(alpha = if (dark) 0.10f else 0.55f) else Color.Transparent)
                    .clickable { onSelect(spec.tab) },
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center
            ) {
                TabGlyph(spec.tab, tint, if (dark) IOS.tabBar else Color.White)
                Spacer(Modifier.height(2.dp))
                Text(spec.label, fontSize = 10.sp, color = tint, fontWeight = FontWeight.Normal)
            }
        }
    }
}

@Composable
private fun TabGlyph(tab: R1Tab, tint: Color, background: Color) {
    Canvas(Modifier.size(24.dp)) {
        val w = size.width
        val h = size.height
        when (tab) {
            R1Tab.RIDE -> {
                val stroke = androidx.compose.ui.graphics.drawscope.Stroke(width = w * 0.085f, cap = androidx.compose.ui.graphics.StrokeCap.Round)
                val p1 = Path().apply { moveTo(w * 0.34f, h * 0.10f); lineTo(w * 0.16f, h * 0.90f) }
                val p2 = Path().apply { moveTo(w * 0.66f, h * 0.10f); lineTo(w * 0.84f, h * 0.90f) }
                drawPath(p1, tint, style = stroke)
                drawPath(p2, tint, style = stroke)
                for (i in 0..2) {
                    val y = h * (0.24f + i * 0.25f)
                    drawLine(tint, Offset(w * 0.5f, y), Offset(w * 0.5f, y + h * 0.11f), strokeWidth = w * 0.075f, cap = androidx.compose.ui.graphics.StrokeCap.Round)
                }
            }
            R1Tab.LIBRARY -> {
                val corner = androidx.compose.ui.geometry.CornerRadius(w * 0.14f, w * 0.14f)
                drawRoundRect(tint.copy(alpha = 0.45f), topLeft = Offset(w * 0.10f, h * 0.26f), size = androidx.compose.ui.geometry.Size(w * 0.72f, h * 0.62f), cornerRadius = corner, style = androidx.compose.ui.graphics.drawscope.Stroke(width = w * 0.08f))
                drawRoundRect(tint, topLeft = Offset(w * 0.20f, h * 0.18f), size = androidx.compose.ui.geometry.Size(w * 0.72f, h * 0.62f), cornerRadius = corner)
                val tri = Path().apply { moveTo(w * 0.48f, h * 0.38f); lineTo(w * 0.68f, h * 0.49f); lineTo(w * 0.48f, h * 0.60f); close() }
                drawPath(tri, background)
            }
            R1Tab.DEVICE -> {
                val corner = androidx.compose.ui.geometry.CornerRadius(w * 0.14f, w * 0.14f)
                drawRoundRect(tint, topLeft = Offset(w * 0.08f, h * 0.28f), size = androidx.compose.ui.geometry.Size(w * 0.84f, h * 0.56f), cornerRadius = corner)
                val bump = Path().apply { moveTo(w * 0.32f, h * 0.28f); lineTo(w * 0.40f, h * 0.15f); lineTo(w * 0.60f, h * 0.15f); lineTo(w * 0.68f, h * 0.28f); close() }
                drawPath(bump, tint)
                drawCircle(background, radius = w * 0.16f, center = Offset(w * 0.5f, h * 0.56f))
                drawCircle(tint, radius = w * 0.08f, center = Offset(w * 0.5f, h * 0.56f))
            }
            R1Tab.MORE -> {
                drawCircle(tint, radius = w * 0.40f, center = Offset(w * 0.5f, h * 0.5f))
                for (dx in listOf(-0.16f, 0f, 0.16f)) {
                    drawCircle(background, radius = w * 0.055f, center = Offset(w * (0.5f + dx), h * 0.5f))
                }
            }
        }
    }
}

@Composable
private fun IosCard(
    modifier: Modifier = Modifier,
    padding: Dp = 16.dp,
    corner: Dp = 16.dp,
    background: Color? = null,
    shadow: Boolean = false,
    content: @Composable ColumnScope.() -> Unit
) {
    val dark = androidx.compose.foundation.isSystemInDarkTheme()
    val bg = background ?: if (dark) IOS.card else Color.White
    val shaped = if (shadow) modifier.fillMaxWidth().shadow(16.dp, RoundedCornerShape(corner), clip = false) else modifier.fillMaxWidth()
    Column(
        shaped
            .clip(RoundedCornerShape(corner))
            .background(bg)
            .padding(padding),
        content = content
    )
}

@Composable
private fun IosButton(title: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true) {
    Button(
        onClick = onClick, enabled = enabled, modifier = modifier.height(46.dp),
        shape = RoundedCornerShape(14.dp),
        colors = ButtonDefaults.buttonColors(containerColor = IOS.blue, contentColor = Color.White, disabledContainerColor = IOS.blue.copy(alpha = 0.35f), disabledContentColor = Color.White.copy(alpha = 0.6f)),
        contentPadding = PaddingValues(horizontal = 18.dp)
    ) { Text(title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold) }
}

@Composable
private fun ToolbarCapsuleButton(title: String, onClick: () -> Unit) {
    val dark = androidx.compose.foundation.isSystemInDarkTheme()
    Box(
        Modifier.clip(RoundedCornerShape(22.dp)).background(if (dark) IOS.card2.copy(alpha = 0.9f) else Color.White)
            .clickable { onClick() }.padding(horizontal = 18.dp, vertical = 9.dp)
    ) { Text(title, color = IOS.blue, fontSize = 17.sp) }
}

@Composable
private fun StatusView(app: R1App) {
    val connected by app.connected.collectAsState()
    val bt by app.bluetoothConnected.collectAsState()
    val message by app.connectionMessage.collectAsState()
    val any = connected || bt
    val text = if (any) "Conectado" else message
    if (connected && bt) {
        val content = @Composable { color: Color ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.Filled.CheckCircle, null, tint = color, modifier = Modifier.size(18.dp))
                Text(text, color = color, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            }
        }
        Box(contentAlignment = Alignment.Center) {
            Box(Modifier.clip(DiagonalHalfShape(topRight = false))) { content(IOS.green) }
            Box(Modifier.clip(DiagonalHalfShape(topRight = true))) { content(IOS.blue) }
        }
    } else {
        val color = if (connected) IOS.green else if (bt) IOS.blue else IOS.secondary
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(if (any) Icons.Filled.CheckCircle else Icons.Filled.ErrorOutline, null, tint = color, modifier = Modifier.size(18.dp))
            Text(text, color = color, fontSize = 15.sp, fontWeight = FontWeight.Medium)
        }
    }
}

private class DiagonalHalfShape(private val topRight: Boolean) : Shape {
    override fun createOutline(size: androidx.compose.ui.geometry.Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val path = Path()
        if (topRight) {
            path.moveTo(0f, 0f); path.lineTo(size.width, 0f); path.lineTo(size.width, size.height)
        } else {
            path.moveTo(0f, 0f); path.lineTo(0f, size.height); path.lineTo(size.width, size.height)
        }
        path.close()
        return Outline.Generic(path)
    }
}

@Composable
private fun RideScreen(app: R1App) {
    val connected by app.connected.collectAsState()
    val previewFrame by app.previewFrame.collectAsState()
    val previewLive by app.previewLive.collectAsState()
    val previewError by app.previewError.collectAsState()
    val remote by app.remoteItems.collectAsState()
    val capacity by app.cardCapacityGB.collectAsState()
    val music by app.music.collectAsState()
    val toast by app.toast.collectAsState()
    val settings by app.settings.collectAsState()
    val settingsLoading by app.settingsLoading.collectAsState()
    var showMusicPlayer by remember { mutableStateOf(false) }
    val used = remote.sumOf { it.sizeBytes }
    val resolution = settings.firstOrNull { it.id == 0x000L && !it.failed }?.value
    val wdr = settings.firstOrNull { it.id == 0x004L && !it.failed }?.value
    val audio = settings.firstOrNull { it.id == 0x005L && !it.failed }?.value
    val modeValues = if (connected) listOfNotNull(resolution?.takeIf { it != "—" }, wdr?.takeIf { it != "—" }?.let { "WDR $it" }) else emptyList()
    val cameraReady = connected
    val modeReady = connected && modeValues.isNotEmpty()
    val storageReady = connected && used > 0 && used.toDouble() / (capacity.toLong() * 1024 * 1024 * 1024) < 0.95
    val audioReady = connected && audio != null && audio != "—"
    val readyCount = listOf(cameraReady, modeReady, storageReady, audioReady).count { it }
    val allReady = readyCount == 4
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 0.dp, bottom = 96.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp)
    ) {
        item {
            Column(Modifier.fillMaxWidth()) {
                Text("Ruta", fontSize = 34.sp, fontWeight = FontWeight.Bold, color = IOS.label)
                Spacer(Modifier.height(4.dp))
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("R1-Plus", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = IOS.secondary, modifier = Modifier.weight(1f))
                    StatusView(app)
                }
            }
        }
        item { MusicCard(app, music, onOpenPlayer = { showMusicPlayer = true }) }
        item {
            val frame = previewFrame
            val bmp = remember(frame) { frame?.let { runCatching { BitmapFactory.decodeByteArray(it, 0, it.size) }.getOrNull() } }
            if (previewLive && bmp != null) {
                Image(
                    bmp.asImageBitmap(), "Vista previa en vivo",
                    Modifier.fillMaxWidth().height(320.dp).clip(RoundedCornerShape(18.dp)),
                    contentScale = ContentScale.Crop
                )
            } else {
                CameraPlaceholder(app, connected, previewLive, previewError)
            }
        }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(if (allReady) "Verificaciones completas" else "Verificaciones pendientes", fontSize = 22.sp, fontWeight = FontWeight.Bold, color = IOS.label)
                        Text("Comprobado recién", fontSize = 15.sp, color = IOS.secondary)
                    }
                    Text("$readyCount / 4", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = if (allReady) IOS.green else IOS.orange)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    ReadinessCard("Cámara", if (connected) "GPSOCKET" else "Sin comprobar", cameraReady, Modifier.weight(1f))
                    ReadinessCard("Modo", if (modeReady) modeValues.joinToString(" · ") else if (connected && settingsLoading) "Leyendo…" else "Sin comprobar", modeReady, Modifier.weight(1f))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    ReadinessCard("microSD", if (used > 0) "${formatGB(used)} / ${capacity} GB" else "Sin comprobar", storageReady, Modifier.weight(1f))
                    ReadinessCard("Audio", if (audioReady) audio ?: "Sin comprobar" else "Sin comprobar", audioReady, Modifier.weight(1f))
                }
                IosCard(padding = 0.dp, corner = 16.dp, modifier = Modifier.clickable {
                    app.refreshDevice(); app.toast.value = "Comprobando cámara…"
                }) {
                    Row(Modifier.padding(horizontal = 16.dp, vertical = 13.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text("Comprobar ahora", fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = IOS.label)
                            Text("Verificaciones automáticas · alerta por audio si hace falta", fontSize = 15.sp, color = IOS.secondary, lineHeight = 20.sp)
                        }
                        Icon(Icons.Filled.ChevronRight, null, tint = IOS.secondary)
                    }
                }
            }
        }
        if (toast != null) item {
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                Text(toast ?: "", color = IOS.label, fontSize = 14.sp,
                    modifier = Modifier.clip(RoundedCornerShape(18.dp)).background(Color(0xFF2C2C2E)).clickable { app.toast.value = null }.padding(horizontal = 16.dp, vertical = 9.dp))
            }
        }
    }
    if (showMusicPlayer) MusicPlayerDialog(app, music, onDismiss = { showMusicPlayer = false })
}

@Composable
private fun ReadinessCard(title: String, value: String, ready: Boolean, modifier: Modifier = Modifier) {
    IosCard(modifier = modifier, padding = 16.dp, corner = 16.dp) {
        Text(title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = IOS.secondary)
        Spacer(Modifier.height(8.dp))
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Icon(if (ready) Icons.Filled.CheckCircle else Icons.Filled.RemoveCircleOutline, null, tint = if (ready) IOS.green else IOS.orange, modifier = Modifier.size(15.dp))
            Text(value, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = if (ready) IOS.green else IOS.orange, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun StatusPill(text: String, icon: androidx.compose.ui.graphics.vector.ImageVector, tint: Color) {
    Row(
        Modifier.clip(RoundedCornerShape(20.dp)).background(Color.White.copy(alpha = 0.10f))
            .border(0.5.dp, Color.White.copy(alpha = 0.18f), RoundedCornerShape(20.dp))
            .padding(horizontal = 10.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        Icon(icon, null, tint = tint, modifier = Modifier.size(13.dp))
        Text(text, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = tint)
    }
}

@Composable
private fun CameraPlaceholder(app: R1App, connected: Boolean, previewLive: Boolean, previewError: String?) {
    Box(Modifier.fillMaxWidth().heightIn(min = 280.dp).clip(RoundedCornerShape(18.dp)).background(IOS.card)) {
        Canvas(Modifier.fillMaxSize()) {
            val path = Path()
            path.moveTo(size.width * 0.65f, 0f)
            path.lineTo(size.width * 0.33f, size.height)
            drawPath(path, color = Color.White.copy(alpha = 0.12f), style = androidx.compose.ui.graphics.drawscope.Stroke(width = 2f))
        }
        Column(Modifier.fillMaxSize().padding(18.dp)) {
            val label = if (!connected) "SIN CONEXIÓN" else if (previewLive) "CONECTANDO" else if (previewError != null) "NO DISPONIBLE" else "DETENIDA"
            val icon = if (previewLive) Icons.Filled.Sync else if (!connected) Icons.Filled.WifiOff else Icons.Filled.StopCircle
            StatusPill(label, icon, IOS.blue)
            Spacer(Modifier.height(30.dp))
            Spacer(Modifier.weight(1f))
            Text(
                if (!connected) "Sin conexión" else if (previewLive) "Iniciando vista previa" else if (previewError != null) "Vista previa no disponible" else "Vista previa detenida",
                fontSize = 22.sp, fontWeight = FontWeight.Bold, color = IOS.label, lineHeight = 26.sp
            )
            Spacer(Modifier.height(4.dp))
            Text(
                if (!connected) "Configurá la conexión Wi‑Fi para ver la cámara." else if (previewError != null) previewError ?: "Comprobá la conexión." else "Iniciá la vista previa cuando estés listo.",
                fontSize = 15.sp, color = IOS.secondary, lineHeight = 20.sp
            )
            Spacer(Modifier.height(14.dp))
            if (!connected) IosButton("Configurar conexión", { app.setTab(R1Tab.MORE) })
            else if (!previewLive) IosButton("Iniciar vista previa", { app.startPreview() })
        }
    }
}

@Composable
private fun MusicArtwork(art: Bitmap?, size: Dp = 92.dp, corner: Dp = 14.dp) {
    Box(
        Modifier.size(size).shadow(10.dp, RoundedCornerShape(corner)).clip(RoundedCornerShape(corner))
            .background(Brush.linearGradient(listOf(IOS.blue.copy(alpha = 0.95f), Color.Black.copy(alpha = 0.85f)), start = Offset.Zero, end = Offset(300f, 300f))),
        contentAlignment = Alignment.Center
    ) {
        if (art != null) {
            Image(art.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        } else {
            Icon(Icons.Filled.MusicNote, null, tint = Color.White, modifier = Modifier.size(size * 0.38f))
        }
    }
}

@Composable
private fun MusicCard(app: R1App, music: MusicUi, onOpenPlayer: () -> Unit) {
    val hasItem = music.enabled && music.available
    IosCard(
        padding = 18.dp, corner = 22.dp,
        background = IOS.card.copy(alpha = 0.94f),
        shadow = true
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            MusicArtwork(music.artwork)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(if (hasItem) music.title else "Música", fontSize = 20.sp, fontWeight = FontWeight.Bold, color = IOS.label, maxLines = 2, overflow = TextOverflow.Ellipsis, lineHeight = 24.sp)
                Text(if (hasItem) music.artist.ifEmpty { "Música" } else if (music.enabled) "Sin reproducción" else "Sin reproducción", fontSize = 15.sp, fontWeight = FontWeight.Medium, color = if (hasItem) IOS.blue else IOS.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (hasItem && music.album.isNotEmpty()) Text(music.album, fontSize = 12.sp, color = IOS.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Box(
                Modifier.size(44.dp).clip(CircleShape).background(IOS.card2).clickable { onOpenPlayer() },
                contentAlignment = Alignment.Center
            ) { Icon(Icons.Filled.OpenInFull, "Abrir reproductor", tint = IOS.label, modifier = Modifier.size(18.dp)) }
        }
        if (hasItem) {
            Spacer(Modifier.height(16.dp))
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                val duration = music.durationMs.coerceAtLeast(1)
                val fraction = (music.positionMs.toFloat() / duration).coerceIn(0f, 1f)
                Slider(
                    value = fraction, onValueChange = { app.musicSeek(it) },
                    colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = IOS.blue, inactiveTrackColor = Color.White.copy(alpha = 0.18f)),
                    modifier = Modifier.fillMaxWidth().height(26.dp)
                )
                Row(Modifier.fillMaxWidth()) {
                    Text(formatMs(music.positionMs), color = IOS.secondary, fontSize = 11.sp, modifier = Modifier.weight(1f))
                    Text("-${formatMs((duration - music.positionMs).coerceAtLeast(0))}", color = IOS.secondary, fontSize = 11.sp)
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                IconButton({ app.musicCommand("shuffle") }, modifier = Modifier.size(44.dp)) { Icon(Icons.Filled.Shuffle, "Aleatorio", tint = IOS.label, modifier = Modifier.size(22.dp)) }
                Spacer(Modifier.weight(1f))
                IconButton({ app.musicCommand("prev") }, modifier = Modifier.size(44.dp)) { Icon(Icons.Filled.SkipPrevious, "Anterior", tint = IOS.label, modifier = Modifier.size(23.dp)) }
                Spacer(Modifier.weight(1f))
                Button({ app.musicCommand("play") }, modifier = Modifier.size(64.dp), shape = CircleShape, colors = ButtonDefaults.buttonColors(containerColor = Color.Transparent, contentColor = IOS.label), contentPadding = PaddingValues(0.dp)) {
                    Icon(if (music.playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, "Reproducir o pausar", tint = IOS.label, modifier = Modifier.size(36.dp))
                }
                Spacer(Modifier.weight(1f))
                IconButton({ app.musicCommand("next") }, modifier = Modifier.size(44.dp)) { Icon(Icons.Filled.SkipNext, "Siguiente", tint = IOS.label, modifier = Modifier.size(23.dp)) }
                Spacer(Modifier.weight(1f))
                IconButton({ app.musicCommand("repeat") }, modifier = Modifier.size(44.dp)) { Icon(Icons.Filled.Repeat, "Repetir", tint = IOS.label, modifier = Modifier.size(22.dp)) }
            }
        } else {
            Spacer(Modifier.height(16.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(
                    { if (music.enabled) app.openMusicApp() else app.openNotificationAccessSettings() },
                    modifier = Modifier.weight(1f).height(44.dp), shape = RoundedCornerShape(13.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = IOS.blue, contentColor = Color.White),
                    contentPadding = PaddingValues(horizontal = 8.dp)
                ) { Text(if (music.enabled) "Abrir música" else "Permitir acceso", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1) }
                OutlinedButton(
                    { onOpenPlayer() }, shape = RoundedCornerShape(13.dp),
                    border = androidx.compose.foundation.BorderStroke(1.dp, IOS.separator),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = IOS.label),
                    contentPadding = PaddingValues(horizontal = 8.dp),
                    modifier = Modifier.weight(1f).height(44.dp)
                ) { Text("Abrir reproductor", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1) }
            }
        }
    }
}

@Composable
private fun MusicPlayerDialog(app: R1App, music: MusicUi, onDismiss: () -> Unit) {
    BackHandler(onBack = onDismiss)
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(IOS.background)) {
            if (music.artwork != null) {
                Image(music.artwork.asImageBitmap(), null, Modifier.fillMaxSize().background(Color.Black).alphaBlur(), contentScale = ContentScale.Crop)
            }
            Column(Modifier.fillMaxSize().padding(horizontal = 24.dp, vertical = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onDismiss, modifier = Modifier.size(44.dp)) { Icon(Icons.Filled.KeyboardArrowDown, "Cerrar", tint = Color.White, modifier = Modifier.size(28.dp)) }
                    Spacer(Modifier.weight(1f))
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text("REPRODUCIENDO", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color.White.copy(alpha = 0.65f))
                        Text("Música", fontSize = 11.sp, color = Color.White.copy(alpha = 0.45f))
                    }
                    Spacer(Modifier.weight(1f))
                    IconButton({ app.openNotificationAccessSettings() }, modifier = Modifier.size(44.dp)) { Icon(Icons.Filled.MoreHoriz, "Más opciones", tint = Color.White, modifier = Modifier.size(24.dp)) }
                }
                Spacer(Modifier.weight(1f))
                if (!music.enabled) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)) {
                        Icon(Icons.Filled.MusicNote, null, tint = Color.White.copy(alpha = 0.7f), modifier = Modifier.size(64.dp))
                        Text("Permitir control de música", fontSize = 22.sp, fontWeight = FontWeight.Bold, color = Color.White)
                        Text("R1-Plus muestra y controla la reproducción activa mediante MediaSession usando el acceso a notificaciones.", fontSize = 15.sp, color = Color.White.copy(alpha = 0.7f), textAlign = TextAlign.Center)
                        IosButton("Permitir acceso", { app.openNotificationAccessSettings() })
                    }
                } else if (!music.available) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
                        Icon(Icons.Filled.MusicNote, null, tint = Color.White.copy(alpha = 0.7f), modifier = Modifier.size(64.dp))
                        Text("Sin reproducción", fontSize = 22.sp, fontWeight = FontWeight.Bold, color = Color.White)
                    }
                } else {
                    val duration = music.durationMs.coerceAtLeast(1)
                    MusicArtwork(music.artwork, size = 310.dp, corner = 18.dp)
                    Spacer(Modifier.height(28.dp))
                    Text(music.title.ifEmpty { "Sin título" }, fontSize = 24.sp, fontWeight = FontWeight.Bold, color = Color.White, textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Spacer(Modifier.height(4.dp))
                    Text(music.artist, fontSize = 20.sp, color = Color.White.copy(alpha = 0.7f), textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (music.album.isNotEmpty()) { Spacer(Modifier.height(2.dp)); Text(music.album, fontSize = 16.sp, color = Color.White.copy(alpha = 0.45f), textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                    Spacer(Modifier.height(20.dp))
                    Slider(
                        value = (music.positionMs.toFloat() / duration).coerceIn(0f, 1f), onValueChange = { app.musicSeek(it) },
                        colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = Color.White, inactiveTrackColor = Color.White.copy(alpha = 0.25f)),
                        modifier = Modifier.fillMaxWidth()
                    )
                    Row(Modifier.fillMaxWidth()) {
                        Text(formatMs(music.positionMs), color = Color.White.copy(alpha = 0.6f), fontSize = 12.sp, modifier = Modifier.weight(1f))
                        Text("-${formatMs((duration - music.positionMs).coerceAtLeast(0))}", color = Color.White.copy(alpha = 0.6f), fontSize = 12.sp)
                    }
                    Spacer(Modifier.height(10.dp))
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        IconButton({ app.musicCommand("prev") }) { Icon(Icons.Filled.SkipPrevious, "Anterior", tint = Color.White, modifier = Modifier.size(34.dp)) }
                        Spacer(Modifier.weight(1f))
                        IconButton({ app.musicCommand("play") }, modifier = Modifier.size(64.dp)) { Icon(if (music.playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, "Reproducir o pausar", tint = Color.White, modifier = Modifier.size(42.dp)) }
                        Spacer(Modifier.weight(1f))
                        IconButton({ app.musicCommand("next") }) { Icon(Icons.Filled.SkipNext, "Siguiente", tint = Color.White, modifier = Modifier.size(34.dp)) }
                    }
                }
                Spacer(Modifier.weight(1f))
            }
        }
    }
}

private fun Modifier.alphaBlur(): Modifier = this.then(Modifier.graphicsLayer(alpha = 0.18f))

@Composable
private fun dayLabel(ts: Long): String {
    val cal = java.util.Calendar.getInstance().apply { timeInMillis = ts; set(java.util.Calendar.HOUR_OF_DAY, 0); set(java.util.Calendar.MINUTE, 0); set(java.util.Calendar.SECOND, 0); set(java.util.Calendar.MILLISECOND, 0) }
    val today = java.util.Calendar.getInstance().apply { set(java.util.Calendar.HOUR_OF_DAY, 0); set(java.util.Calendar.MINUTE, 0); set(java.util.Calendar.SECOND, 0); set(java.util.Calendar.MILLISECOND, 0) }
    val yesterday = (today.clone() as java.util.Calendar).apply { add(java.util.Calendar.DAY_OF_YEAR, -1) }
    return when (cal.timeInMillis) {
        today.timeInMillis -> "Hoy"
        yesterday.timeInMillis -> "Ayer"
        else -> SimpleDateFormat("d MMM", Locale.getDefault()).format(Date(cal.timeInMillis))
    }
}

@Composable
private fun LibraryScreen(app: R1App) {
    val remote by app.remoteItems.collectAsState()
    val local by app.localItems.collectAsState()
    val localThumbs by app.localThumbs.collectAsState()
    val loading by app.libraryLoading.collectAsState()
    val downloads by app.downloads.collectAsState()
    val thumbs by app.thumbnails.collectAsState()
    val message by app.libraryMessage.collectAsState()
    val toast by app.toast.collectAsState()
    val connected by app.connected.collectAsState()
    val columns by app.libraryColumns.collectAsState()
    val formatAlert by app.formatAlertMessage.collectAsState()
    var actionItem by remember { mutableStateOf<RemoteItem?>(null) }
    var localPlay by remember { mutableStateOf<LocalMedia?>(null) }
    var localAction by remember { mutableStateOf<LocalMedia?>(null) }
    var showDeleteAll by remember { mutableStateOf(false) }
    val allDays = remember(remote, local) {
        val days = mutableListOf<Long>()
        (local.map { it.timestamp } + remote.map { it.timestamp }).forEach { ts ->
            val cal = java.util.Calendar.getInstance().apply { timeInMillis = ts; set(java.util.Calendar.HOUR_OF_DAY, 0); set(java.util.Calendar.MINUTE, 0); set(java.util.Calendar.SECOND, 0); set(java.util.Calendar.MILLISECOND, 0) }
            if (!days.contains(cal.timeInMillis)) days.add(cal.timeInMillis)
        }
        days.sortedDescending()
    }
    var selectedDay by remember { mutableStateOf<Long?>(null) }
    val activeDay = selectedDay?.takeIf { allDays.contains(it) } ?: allDays.firstOrNull()
    val localDay = remember(local, activeDay) { local.filter { sameDay(it.timestamp, activeDay) } }
    val remoteDay = remember(remote, activeDay) { remote.filter { sameDay(it.timestamp, activeDay) } }
    val listMode = columns == 0
    LazyVerticalGrid(
        columns = GridCells.Fixed(if (listMode) 1 else columns),
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 100.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item(span = { GridItemSpan(maxLineSpan) }) {
            Column(Modifier.fillMaxWidth()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Spacer(Modifier.weight(1f))
                    if (loading) CircularProgressIndicator(Modifier.size(22.dp).padding(end = 10.dp), strokeWidth = 2.dp, color = IOS.blue)
                    ToolbarCapsuleButton("Actualizar") { app.retryLibrary() }
                }
                Text("Biblioteca", fontSize = 34.sp, fontWeight = FontWeight.Bold, color = IOS.label)
                Spacer(Modifier.height(6.dp))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text("Grabaciones", fontSize = 22.sp, fontWeight = FontWeight.Bold, color = IOS.label)
                        Text(if (remote.isEmpty()) "Videos locales · fotograma de apertura" else "Grabaciones del iPhone/Android y del intercomunicador", fontSize = 15.sp, color = IOS.secondary)
                    }
                    var menuOpen by remember { mutableStateOf(false) }
                    Box {
                        Box(
                            Modifier.size(44.dp).clip(RoundedCornerShape(11.dp)).background(IOS.card).clickable { menuOpen = true },
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                when (columns) { 0 -> Icons.Filled.ViewList; 5 -> Icons.Filled.GridView; 4 -> Icons.Filled.Apps; else -> Icons.Filled.GridOn }
                                , "Presentación", tint = IOS.blue, modifier = Modifier.size(21.dp)
                            )
                        }
                        DropdownMenu(menuOpen, { menuOpen = false }) {
                            listOf(0 to "Lista", 5 to "Cuadrícula pequeña", 4 to "Cuadrícula mediana", 3 to "Cuadrícula grande").forEach { (cols, label) ->
                                DropdownMenuItem(text = { Text(label) }, onClick = { menuOpen = false; app.setLibraryColumns(cols) })
                            }
                        }
                    }
                }
            }
        }
        if (allDays.isNotEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
            Row(
                Modifier.fillMaxWidth().padding(vertical = 4.dp).clip(RoundedCornerShape(9.dp)).background(IOS.card).padding(2.dp),
                horizontalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                allDays.take(5).forEach { day ->
                    val selected = day == activeDay
                    Box(
                        Modifier.weight(1f).clip(RoundedCornerShape(7.dp))
                            .background(if (selected) IOS.selectedSegment else Color.Transparent)
                            .clickable { selectedDay = day }.padding(vertical = 7.dp),
                        contentAlignment = Alignment.Center
                    ) { Text(dayLabel(day), color = IOS.label, fontSize = 15.sp, fontWeight = FontWeight.SemiBold) }
                }
            }
        }
        if (!message.isNullOrEmpty()) item(span = { GridItemSpan(maxLineSpan) }) { Text(message ?: "", color = IOS.secondary, fontSize = 14.sp) }
        if (toast != null) item(span = { GridItemSpan(maxLineSpan) }) { Text(toast ?: "", color = IOS.blue, fontSize = 14.sp) }
        gridItems(localDay, span = { GridItemSpan(if (listMode) maxLineSpan else 1) }) { item ->
            val bytes = localThumbs[item.file.absolutePath]
            val bmp = remember(bytes) { bytes?.let { runCatching { BitmapFactory.decodeByteArray(it, 0, it.size) }.getOrNull() } }
            MediaTile(item.title, bmp, item.isVideo, listMode, null) { localAction = item }
        }
        gridItems(remoteDay, span = { GridItemSpan(if (listMode) maxLineSpan else 1) }) { item ->
            val bytes = thumbs[item.listingIndex]
            val bmp = remember(bytes) { bytes?.let { runCatching { BitmapFactory.decodeByteArray(it, 0, it.size) }.getOrNull() } }
            MediaTile(app.dateTitle(item.timestamp), bmp, item.isVideo, listMode, downloads[item.id]) { actionItem = item }
        }
        if (remoteDay.isEmpty() && localDay.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
            Column(Modifier.fillMaxWidth().padding(top = 40.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(if (connected) Icons.Filled.VideocamOff else Icons.Filled.PhotoLibrary, null, tint = IOS.secondary, modifier = Modifier.size(44.dp))
                Text(if (connected) "No hay grabaciones" else "Conectá con R1-Plus para ver la microSD", fontSize = 20.sp, fontWeight = FontWeight.SemiBold, color = IOS.label)
                if (!connected) Text("Las capturas locales aparecen aquí.", fontSize = 15.sp, color = IOS.secondary)
            }
        }
        if (connected) item(span = { GridItemSpan(maxLineSpan) }) {
            Box(Modifier.fillMaxWidth().padding(vertical = 4.dp), contentAlignment = Alignment.Center) {
                Text("Formatear SD", color = IOS.red, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.clickable { showDeleteAll = true }.padding(horizontal = 20.dp, vertical = 12.dp))
            }
        }
    }
    actionItem?.let { item ->
        val state = downloads[item.id]
        AlertDialog(
            onDismissRequest = { actionItem = null }, containerColor = IOS.card,
            title = { Text(app.dateTitle(item.timestamp), color = IOS.label, fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    if (state is DownloadUi.Downloading) {
                        DialogAction("Cancelar descarga", IOS.red) { actionItem = null; app.cancelDownload(item) }
                    } else {
                        DialogAction("Ver") { actionItem = null; app.startRemotePlayback(item) }
                        DialogAction(if (state is DownloadUi.Failed) "Reintentar descarga" else "Descargar") { actionItem = null; app.startDownload(item) }
                    }
                    DialogAction("Eliminar de la tarjeta", IOS.red) { actionItem = null; app.deleteItem(item) }
                }
            },
            confirmButton = { TextButton({ actionItem = null }) { Text("Cerrar", color = IOS.blue, fontSize = 17.sp) } }
        )
    }
    if (showDeleteAll) {
        AlertDialog(
            onDismissRequest = { showDeleteAll = false }, containerColor = IOS.card,
            title = { Text("¿Formatear SD?", color = IOS.label) },
            text = { Text("Esto borra todas las grabaciones de la tarjeta microSD y no se puede deshacer.", color = IOS.secondary) },
            confirmButton = { TextButton({ showDeleteAll = false; app.deleteAll() }) { Text("Formatear SD", color = IOS.red) } },
            dismissButton = { TextButton({ showDeleteAll = false }) { Text("Cancelar", color = IOS.blue) } }
        )
    }
    formatAlert?.let { message ->
        AlertDialog(
            onDismissRequest = { app.formatAlertMessage.value = null }, containerColor = IOS.card,
            title = { Text("microSD", color = IOS.label, fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
            text = { Text(message, color = IOS.label) },
            confirmButton = { TextButton({ app.formatAlertMessage.value = null }) { Text("OK", color = IOS.blue) } }
        )
    }
    localAction?.let { media ->
        AlertDialog(
            onDismissRequest = { localAction = null }, containerColor = IOS.card,
            title = { Text(media.title, color = IOS.label, fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    DialogAction("Ver") { localAction = null; localPlay = media }
                    DialogAction("Eliminar", IOS.red) { localAction = null; app.deleteLocal(media) }
                }
            },
            confirmButton = { TextButton({ localAction = null }) { Text("Cerrar", color = IOS.blue, fontSize = 17.sp) } }
        )
    }
    localPlay?.let { media ->
        Dialog(onDismissRequest = { localPlay = null }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
            Box(Modifier.fillMaxSize().background(Color.Black)) {
                Column(Modifier.fillMaxSize()) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(media.file.name, Modifier.weight(1f), fontWeight = FontWeight.Bold, color = Color.White, fontSize = 20.sp)
                        IconButton({ localPlay = null }) { Icon(Icons.Filled.Close, "Cerrar", tint = Color.White) }
                    }
                    if (media.isVideo) {
                        AndroidView(factory = { ctx ->
                            VideoView(ctx).apply {
                                setVideoPath(media.file.absolutePath)
                                setOnPreparedListener { mp -> mp.isLooping = false; start() }
                            }
                        }, modifier = Modifier.fillMaxSize())
                    } else {
                        val bmp = remember(media.file) { BitmapFactory.decodeFile(media.file.absolutePath) }
                        if (bmp != null) Image(bmp.asImageBitmap(), media.title, Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
                    }
                }
            }
        }
    }
}

@Composable
private fun MediaTile(title: String, thumbnail: Bitmap?, isVideo: Boolean, listMode: Boolean, download: DownloadUi?, onClick: () -> Unit) {
    if (listMode) {
        Column(Modifier.clickable { onClick() }.padding(vertical = 4.dp)) {
            IosCard(padding = 0.dp, corner = 12.dp) {
                Row(Modifier.fillMaxWidth().padding(10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(Modifier.size(72.dp, 52.dp).clip(RoundedCornerShape(12.dp)).background(IOS.card2), contentAlignment = Alignment.Center) {
                        if (thumbnail != null) Image(thumbnail.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                        else Icon(if (isVideo) Icons.Filled.VideoFile else Icons.Filled.Image, null, tint = IOS.secondary)
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = IOS.label, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        DownloadProgress(download)
                    }
                }
            }
        }
    } else {
        Column(Modifier.clickable { onClick() }, verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Box(Modifier.fillMaxWidth().aspectRatio(4f / 3f).clip(RoundedCornerShape(12.dp)).background(IOS.card2), contentAlignment = Alignment.Center) {
                if (thumbnail != null) Image(thumbnail.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                else Icon(if (isVideo) Icons.Filled.VideoFile else Icons.Filled.VideoFile, null, tint = IOS.secondary, modifier = Modifier.size(24.dp))
                if (download is DownloadUi.Downloading) {
                    LinearProgressIndicator(progress = { (download.progress ?: 0.0).toFloat() }, modifier = Modifier.fillMaxWidth().align(Alignment.BottomCenter), color = IOS.blue, trackColor = Color.White.copy(alpha = 0.2f))
                    Icon(Icons.Filled.Download, null, tint = Color.White, modifier = Modifier.size(22.dp))
                }
            }
            Text(title, fontSize = 11.sp, color = IOS.label, maxLines = 2, overflow = TextOverflow.Ellipsis, lineHeight = 13.sp)
            DownloadProgress(download)
        }
    }
}

@Composable
private fun DownloadProgress(download: DownloadUi?) {
    when (download) {
        is DownloadUi.Downloading -> {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (download.progress != null) {
                    LinearProgressIndicator(progress = { download.progress.toFloat() }, modifier = Modifier.weight(1f), color = IOS.blue, trackColor = Color.White.copy(alpha = 0.18f))
                    Text("${(download.progress * 100).roundToInt()}%", fontSize = 11.sp, color = IOS.secondary)
                } else { CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.5.dp, color = IOS.blue) }
            }
        }
        is DownloadUi.Failed -> Text(download.message, fontSize = 12.sp, color = IOS.orange)
        null -> {}
    }
}

@Composable
private fun DeviceScreen(app: R1App) {
    val connected by app.connected.collectAsState()
    val bt by app.bluetoothConnected.collectAsState()
    val settings by app.settings.collectAsState()
    val diag by app.diagnostics.collectAsState()
    val toast by app.toast.collectAsState()
    var showConfig by remember { mutableStateOf(false) }
    var showDiag by remember { mutableStateOf(false) }
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 112.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        item {
            Column {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Dispositivo", fontSize = 34.sp, fontWeight = FontWeight.Bold, color = IOS.label, modifier = Modifier.weight(1f))
                    ToolbarCapsuleButton("Actualizar") { app.refreshDevice() }
                }
                Spacer(Modifier.height(10.dp))
                Text("R1-Plus", fontSize = 22.sp, fontWeight = FontWeight.Bold, color = IOS.label)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Estado y controles compatibles", fontSize = 14.sp, color = IOS.secondary, modifier = Modifier.weight(1f), maxLines = 1)
                    StatusView(app)
                }
            }
        }
        item {
            IosCard(padding = 0.dp, corner = 12.dp) {
                GroupedStatusRow("GPSOCKET", "Control local", if (connected) "Alcanzable" else "Sin conexión")
                Hairline()
                GroupedStatusRow("RTSP UDP", "Vista previa MJPEG", if (connected) "Listo" else "Sin comprobar")
                Hairline()
                GroupedStatusRow("Bluetooth", "Perfiles verificados", if (bt) "HFP, A2DP, AVRCP" else "No conectado")
            }
        }
        item {
            IosCard(padding = 0.dp, corner = 12.dp) {
                ActionRow("Diagnóstico", "Puertos locales conocidos") { showDiag = true; app.runDiagnostics() }
                Hairline()
                ActionRow("Configuración", "Grabación, foto y sistema") { showConfig = true; if (settings.isEmpty()) app.loadSettings() }
            }
        }
        if (toast != null) item { Text(toast ?: "", color = IOS.blue, fontSize = 14.sp) }
    }
    if (showConfig) ConfigDialog(app, settings, onDismiss = { showConfig = false })
    if (showDiag) DiagnosticsDialog(app, diag, onDismiss = { showDiag = false })
}

@Composable
private fun GroupedStatusRow(title: String, subtitle: String, value: String) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 17.sp, color = IOS.label)
            Text(subtitle, fontSize = 12.sp, color = IOS.secondary)
        }
        Text(value, fontSize = 15.sp, color = IOS.secondary, textAlign = TextAlign.End)
    }
}

@Composable
private fun ActionRow(title: String, subtitle: String, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable { onClick() }.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 17.sp, color = IOS.label)
            Text(subtitle, fontSize = 12.sp, color = IOS.secondary)
        }
        Icon(Icons.Filled.ChevronRight, null, tint = IOS.secondary)
    }
}

@Composable
private fun Hairline() {
    Box(Modifier.fillMaxWidth().padding(start = 16.dp).height(0.5.dp).background(IOS.separator))
}

@Composable
private fun ConfigDialog(app: R1App, settings: List<SafeSetting>, onDismiss: () -> Unit) {
    val loading by app.settingsLoading.collectAsState()
    val message by app.settingsMessage.collectAsState()
    val capacity by app.cardCapacityGB.collectAsState()
    val clockSyncedAt by app.cameraClockSyncedAt.collectAsState()
    val clockFailed by app.cameraClockSyncFailed.collectAsState()
    val context = LocalContext.current
    var expandedHelp by remember { mutableStateOf<Long?>(null) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(IOS.background)) {
            Column(Modifier.fillMaxSize()) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onDismiss) { Text("Cerrar", color = IOS.blue, fontSize = 17.sp) }
                    Text("Configuración", Modifier.weight(1f), textAlign = TextAlign.Center, fontWeight = FontWeight.SemiBold, color = IOS.label, fontSize = 17.sp)
                    TextButton({ app.applyPendingSettings(); onDismiss() }) { Text("Guardar", color = IOS.blue, fontSize = 17.sp, fontWeight = FontWeight.SemiBold) }
                }
                LazyColumn(contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 32.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    item {
                        Column {
                            Text("Ajustes de menú", fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = IOS.label)
                            Text("Los cambios se guardan y se aplican de a uno tras verificar la cámara, con lectura, readback y rollback.", fontSize = 15.sp, color = IOS.secondary)
                        }
                    }
                    item {
                        IosCard(padding = 0.dp, corner = 12.dp) {
                            Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text("microSD", fontSize = 13.sp, color = IOS.secondary)
                                    Text("Capacidad de referencia: $capacity GB", fontSize = 17.sp, color = IOS.label)
                                }
                                var menu by remember { mutableStateOf(false) }
                                Box {
                                    TextButton({ menu = true }) { Text("Cambiar", color = IOS.blue) }
                                    DropdownMenu(menu, { menu = false }) {
                                        listOf(2, 8, 16, 32, 64, 128, 256, 512, 1024, 2048).forEach { gb ->
                                            DropdownMenuItem(text = { Text("$gb GB") }, onClick = { menu = false; app.setCapacity(gb) })
                                        }
                                    }
                                }
                            }
                            Hairline()
                            Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text("Fecha y hora del intercom", fontSize = 17.sp, color = IOS.label)
                                    Text(
                                        when {
                                            clockSyncedAt != null -> "Sincronizado: " + SimpleDateFormat("d MMM yyyy, HH:mm", Locale.getDefault()).format(Date(clockSyncedAt!!))
                                            clockFailed -> "Falló la sincronización"
                                            else -> "Sin sincronizar"
                                        },
                                        fontSize = 12.sp, color = IOS.secondary
                                    )
                                }
                                TextButton({ app.syncCameraClockNow() }) { Text("Sincronizar", color = IOS.blue) }
                            }
                            Text("Usa el comando oficial de hora por Wi‑Fi con la fecha y hora del teléfono; se envía también al conectar y después de formatear. Bluetooth es sólo audio y no ajusta el reloj.", fontSize = 12.sp, color = IOS.secondary, modifier = Modifier.padding(horizontal = 16.dp).padding(bottom = 14.dp))
                        }
                    }
                    if (loading && settings.isEmpty()) item { Row(verticalAlignment = Alignment.CenterVertically) { CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp); Spacer(Modifier.width(8.dp)); Text("Leyendo ajustes…", color = IOS.secondary) } }
                    if (message != null) item { Text(message ?: "", color = IOS.blue, fontSize = 13.sp) }
                    val categories = listOf("Grabación", "Foto", "Sistema")
                    categories.forEach { category ->
                        val group = settings.filter { it.descriptor.category == category }
                        if (group.isNotEmpty()) item {
                            Column {
                                Text(category, fontSize = 13.sp, color = IOS.secondary, modifier = Modifier.padding(start = 4.dp, bottom = 6.dp))
                                IosCard(padding = 0.dp, corner = 12.dp) {
                                    group.forEachIndexed { idx, setting ->
                                        if (idx > 0) Hairline()
                                        SettingRow(app, setting, expandedHelp == setting.id) { expandedHelp = if (expandedHelp == setting.id) null else setting.id }
                                    }
                                }
                            }
                        }
                    }
                    if (settings.any { it.pending != null }) item {
                        IosButton("Aplicar cambios pendientes", { app.applyPendingSettings() }, Modifier.fillMaxWidth())
                    }
                    item {
                        Text("Los ajustes Wi‑Fi y destructivos están excluidos. Versión es solo lectura.", fontSize = 12.sp, color = IOS.secondary)
                    }
                }
            }
        }
    }
}

@Composable
private fun SettingRow(app: R1App, setting: SafeSetting, showHelp: Boolean, toggleHelp: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 9.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                Text(setting.title, fontSize = 17.sp, color = IOS.label)
                IconButton(toggleHelp, modifier = Modifier.size(38.dp)) {
                    Icon(
                        if (showHelp) Icons.Filled.Help else Icons.Filled.HelpOutline,
                        if (showHelp) "Ocultar ayuda" else "Mostrar ayuda",
                        tint = if (showHelp) IOS.blue else IOS.secondary,
                        modifier = Modifier.size(22.dp)
                    )
                }
            }
            if (setting.descriptor.writable && setting.options.isNotEmpty()) {
                var open by remember { mutableStateOf(false) }
                Box {
                    Row(
                        Modifier.clickable { open = true }.padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text(setting.pending ?: setting.value, color = IOS.blue, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 170.dp))
                        Icon(Icons.Filled.UnfoldMore, null, tint = IOS.secondary, modifier = Modifier.size(16.dp))
                    }
                    DropdownMenu(open, { open = false }) {
                        setting.options.forEach { option ->
                            DropdownMenuItem(text = { Text(option) }, onClick = { open = false; app.selectSetting(setting.id, option) })
                        }
                    }
                }
            } else {
                Column(horizontalAlignment = Alignment.End) {
                    Text(if (setting.failed) "Error de lectura" else setting.value, fontSize = 16.sp, color = if (setting.failed) IOS.red else IOS.secondary, textAlign = TextAlign.End)
                }
            }
        }
        if (setting.pending != null) HStackPending(setting)
        if (setting.pendingOutcome != null) Text(setting.pendingOutcome, fontSize = 13.sp, color = IOS.secondary)
        if (showHelp) {
            Text(
                setting.descriptor.help, fontSize = 12.sp, color = IOS.secondary,
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(IOS.card2).padding(horizontal = 10.dp, vertical = 8.dp)
            )
        }
    }
}

@Composable
private fun HStackPending(setting: SafeSetting) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("Pendiente: ${setting.pending}", fontSize = 12.sp, color = IOS.secondary, modifier = Modifier.weight(1f))
        Text("Quitar", fontSize = 12.sp, color = IOS.blue)
    }
}

@Composable
private fun DiagnosticsDialog(app: R1App, diag: List<Pair<String, String>>, onDismiss: () -> Unit) {
    Dialog(onDismissRequest = onDismiss) {
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(IOS.card).padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Diagnóstico", fontSize = 20.sp, fontWeight = FontWeight.Bold, color = IOS.label)
            if (diag.isEmpty()) Text("Sin comprobaciones todavía.", color = IOS.secondary)
            diag.forEach { (k, v) -> Row(Modifier.fillMaxWidth()) { Text(k, Modifier.weight(1f), color = IOS.label); Text(v, color = IOS.secondary) } }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton({ app.runDiagnostics() }) { Text("Comprobar", color = IOS.blue) }
                TextButton(onDismiss) { Text("Cerrar", color = IOS.blue) }
            }
        }
    }
}

@Composable
private fun MoreScreen(app: R1App) {
    val wifi by app.wifiState.collectAsState()
    val bt by app.bluetoothConnected.collectAsState()
    val connected by app.connected.collectAsState()
    val settings by app.settings.collectAsState()
    val pendingCount = settings.count { it.pending != null }
    var showConnection by remember { mutableStateOf(false) }
    var showConfig by remember { mutableStateOf(false) }
    var showAutomation by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val toast by app.toast.collectAsState()
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 112.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        item {
            Column {
                Text("Más", fontSize = 34.sp, fontWeight = FontWeight.Bold, color = IOS.label)
                Spacer(Modifier.height(4.dp))
                Text("Herramientas", fontSize = 22.sp, fontWeight = FontWeight.Bold, color = IOS.label)
                Text("Conexión, ajustes y automatización", fontSize = 15.sp, color = IOS.secondary)
            }
        }
        item {
            IosCard(padding = 0.dp, corner = 12.dp) {
                MoreRow("Conexión", "Configurar y verificar", "Freedconn") { showConnection = true }
                Hairline()
                MoreRow("Configuración", "Aplicar cuando esté conectado", "$pendingCount pendientes") { showConfig = true; if (settings.isEmpty()) app.loadSettings() }
                Hairline()
                MoreRow("Alerta de audio", "Salida elegida por Android", "Probar") { app.toast.value = "Alerta de audio de prueba" }
                Hairline()
                MoreRow("Automatización", "Preparar mi cámara", "Ajustes") { showAutomation = true }
                Hairline()
                MoreRow("Exportar informe", "Estado y diagnóstico sanitizado", "Compartir") {
                    try {
                        val text = "R1-Plus Android\nWi-Fi: ${if (connected) "conectada" else "sin conexión"}\nBluetooth: ${if (bt) "conectado" else "no conectado"}\nRemotos: ${app.remoteItems.value.size}\nLocales: ${app.localItems.value.size}"
                        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), "Compartir informe"))
                    } catch (_: Exception) {}
                }
                Hairline()
                MoreRow("Almacenamiento local", "Capturas de esta app", formatBytes(app.localItems.value.sumOf { it.file.length() })) {
                    app.toast.value = "Carpeta: ${app.mediaDir.absolutePath}"
                }
            }
        }
        if (toast != null) item { Text(toast ?: "", color = IOS.blue, fontSize = 14.sp) }
        item {
            Text("Contraseña en almacenamiento privado. Sin control por Bluetooth ni grabación no verificada.", fontSize = 13.sp, color = IOS.secondary)
        }
    }
    if (showConnection) ConnectionDialog(app, wifi, bt, connected, onDismiss = { showConnection = false })
    if (showConfig) ConfigDialog(app, settings, onDismiss = { showConfig = false })
    if (showAutomation) {
        Dialog(onDismissRequest = { showAutomation = false }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
            Box(Modifier.fillMaxSize().background(IOS.background)) {
                Column(Modifier.fillMaxSize()) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        TextButton({ showAutomation = false }) { Text("Cerrar", color = IOS.blue) }
                        Text("Automatización", Modifier.weight(1f), textAlign = TextAlign.Center, fontWeight = FontWeight.SemiBold, color = IOS.label)
                        Spacer(Modifier.width(48.dp))
                    }
                    LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        item {
                            IosCard(corner = 12.dp) {
                                Text("Automatización asistida", fontWeight = FontWeight.Bold, color = IOS.label, fontSize = 17.sp)
                                Spacer(Modifier.height(6.dp))
                                Text("En Android podés abrir la app desde un Atajo del sistema o Quick Settings y ejecutar «Comprobar ahora». El encendido y la grabación siguen dependiendo de los controles físicos del intercom.", color = IOS.label, fontSize = 15.sp)
                            }
                        }
                        item {
                            IosCard(corner = 12.dp) {
                                Text("Descargas en segundo plano", fontWeight = FontWeight.Bold, color = IOS.label, fontSize = 17.sp)
                                Spacer(Modifier.height(6.dp))
                                Text("Android usa un servicio en primer plano con notificación para seguir descargando con la pantalla apagada o la app en segundo plano. Las descargas se guardan en Biblioteca y en la Galería (Movies/FreedConn).", color = IOS.label, fontSize = 15.sp)
                            }
                        }
                        item {
                            IosCard(corner = 12.dp) {
                                Text("Música", fontWeight = FontWeight.Bold, color = IOS.label, fontSize = 17.sp)
                                Spacer(Modifier.height(6.dp))
                                Text("El controlador de Ruta usa MediaSession del sistema; requiere acceso a notificaciones para leer y controlar la reproducción activa.", color = IOS.label, fontSize = 15.sp)
                                Spacer(Modifier.height(8.dp))
                                Text("Permitir acceso", color = IOS.blue, fontSize = 16.sp, modifier = Modifier.clickable { app.openNotificationAccessSettings() })
                            }
                        }
                        item {
                            IosCard(corner = 12.dp) {
                                Text("Conexión", fontWeight = FontWeight.Bold, color = IOS.label, fontSize = 17.sp)
                                Spacer(Modifier.height(6.dp))
                                Text("Wi‑Fi lleva control y vista previa en la red local. Bluetooth sólo aporta perfiles de audio (HFP/A2DP/AVRCP). Android puede solicitar Freedconn directamente mediante WifiNetworkSpecifier; también funciona la conexión manual en Ajustes > Wi‑Fi.", color = IOS.label, fontSize = 15.sp)
                            }
                        }
                        item {
                            IosCard(corner = 12.dp) {
                                Text("Privacidad", fontWeight = FontWeight.Bold, color = IOS.label, fontSize = 17.sp)
                                Spacer(Modifier.height(6.dp))
                                Text("La contraseña Wi‑Fi se guarda sólo en almacenamiento privado de la app. Las capturas y grabaciones quedan en este dispositivo.", color = IOS.label, fontSize = 15.sp)
                            }
                        }
                        item {
                            IosCard(corner = 12.dp) {
                                LabeledCompact("App", "R1-Plus Ride Console")
                                LabeledCompact("Versión", "1.0")
                                LabeledCompact("Compatibilidad", "Android 8 o superior")
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun MoreRow(title: String, subtitle: String, value: String, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable { onClick() }.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 17.sp, color = IOS.label)
            Text(subtitle, fontSize = 12.sp, color = IOS.secondary)
        }
        Text("$value ·", color = IOS.secondary, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 120.dp))
        Icon(Icons.Filled.ChevronRight, null, tint = IOS.secondary)
    }
}

@Composable
private fun LabeledCompact(title: String, value: String) {
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
        Text(title, Modifier.weight(1f), color = IOS.label, fontSize = 15.sp)
        Text(value, color = IOS.secondary, fontSize = 15.sp)
    }
}

@Composable
private fun ConnectionDialog(app: R1App, wifi: String, bt: Boolean, connected: Boolean, onDismiss: () -> Unit) {
    var password by remember { mutableStateOf("") }
    var reveal by remember { mutableStateOf(false) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(IOS.background)) {
            Column(Modifier.fillMaxSize()) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onDismiss) { Text("Cancelar", color = IOS.blue) }
                    Text("Configurar R1-Plus", Modifier.weight(1f), textAlign = TextAlign.Center, fontWeight = FontWeight.SemiBold, color = IOS.label)
                    TextButton({ app.requestFreedconnWifi(password) }) { Text("Conectar", color = IOS.blue, fontWeight = FontWeight.SemiBold) }
                }
                Column(Modifier.padding(16.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    IosCard(corner = 12.dp) {
                        Text("Wi‑Fi de la cámara", fontSize = 13.sp, color = IOS.secondary)
                        Spacer(Modifier.height(4.dp))
                        Row( verticalAlignment = Alignment.CenterVertically) {
                            Text("Red", Modifier.weight(1f), color = IOS.label, fontSize = 16.sp)
                            Text("Freedconn", color = IOS.secondary, fontSize = 16.sp)
                        }
                        Spacer(Modifier.height(8.dp))
                        OutlinedTextField(
                            password, { password = it }, label = { Text("Contraseña", color = IOS.secondary) }, singleLine = true,
                            visualTransformation = if (reveal) androidx.compose.ui.text.input.VisualTransformation.None else androidx.compose.ui.text.input.PasswordVisualTransformation(),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                            trailingIcon = {
                                IconButton({ reveal = !reveal }) { Icon(if (reveal) Icons.Filled.VisibilityOff else Icons.Filled.Visibility, null, tint = IOS.blue) }
                            },
                            modifier = Modifier.fillMaxWidth(),
                            colors = OutlinedTextFieldDefaults.colors(focusedBorderColor = IOS.blue, unfocusedBorderColor = IOS.separator, focusedTextColor = IOS.label, unfocusedTextColor = IOS.label)
                        )
                        Spacer(Modifier.height(6.dp))
                        Text("Abrí Ajustes > Wi‑Fi del iPhone/Android, elegí Freedconn, ingresá la contraseña y volvé. En Android también podés tocar Conectar para solicitar la red directamente.", fontSize = 13.sp, color = IOS.secondary)
                    }
                    IosCard(corner = 12.dp) {
                        Text("Por qué la conexión es manual", fontWeight = FontWeight.Bold, color = IOS.label, fontSize = 16.sp)
                        Spacer(Modifier.height(6.dp))
                        Text("La app verifica sólo el endpoint local conocido después de que vuelvas. La contraseña se guarda únicamente en almacenamiento privado del dispositivo si elegís guardarla, y nunca se registra ni se anuncia.", fontSize = 13.sp, color = IOS.secondary)
                    }
                    IosCard(corner = 12.dp) {
                        Text("Internet mientras está conectado", fontWeight = FontWeight.Bold, color = IOS.label, fontSize = 16.sp)
                        Spacer(Modifier.height(6.dp))
                        Text("El Wi‑Fi del R1-Plus no tiene internet. En Android podés mantener datos móviles o usar la solicitud de red; iOS ofrece Connectivity Assist desde Ajustes > Wi‑Fi. La app no puede cambiar ni verificar esa opción del sistema.", fontSize = 13.sp, color = IOS.secondary)
                    }
                    IosCard(corner = 12.dp) {
                        Text("Estado actual", fontWeight = FontWeight.Bold, color = IOS.label, fontSize = 16.sp)
                        Spacer(Modifier.height(6.dp))
                        LabeledCompact("Wi‑Fi", if (connected) "Conectado" else "Sin conexión")
                        LabeledCompact("Bluetooth", if (bt) "Conectado" else "No conectado")
                        Text(wifi, fontSize = 13.sp, color = IOS.secondary)
                    }
                    IosButton("Verificar conexión", { app.connect(); onDismiss() }, Modifier.fillMaxWidth())
                    Spacer(Modifier.height(24.dp))
                }
            }
        }
    }
}

@Composable
private fun DialogAction(title: String, color: Color = IOS.blue, onClick: () -> Unit) {
    TextButton(onClick, modifier = Modifier.fillMaxWidth()) {
        Text(title, color = color, fontSize = 17.sp)
    }
}

@Composable
private fun PlaybackScreen(app: R1App) {
    val state by app.playback.collectAsState()
    val s = state ?: return
    BackHandler { app.stopRemotePlayback() }
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        Column(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.Top) {
                Column(Modifier.weight(1f)) {
                    Text(s.title, color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    Text(SimpleDateFormat("d MMM yyyy, h:mm a", Locale.getDefault()).format(Date()), color = IOS.secondary, fontSize = 13.sp)
                }
                IconButton({ app.savePlaybackSnapshot() }) { Icon(Icons.Filled.PhotoCamera, "Captura", tint = Color.White) }
                IconButton({ app.stopRemotePlayback() }) { Icon(Icons.Filled.Close, "Cerrar", tint = Color.White) }
            }
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                val frame = s.frame
                if (frame != null) {
                    val bmp = remember(frame) { runCatching { BitmapFactory.decodeByteArray(frame, 0, frame.size) }.getOrNull() }
                    if (bmp != null) Image(bmp.asImageBitmap(), "Video", Modifier.fillMaxWidth(), contentScale = ContentScale.Fit)
                } else if (s.error != null) Text(s.error ?: "", color = Color.White)
                else CircularProgressIndicator(color = IOS.blue)
            }
            Column(Modifier.padding(horizontal = 24.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                LinearProgressIndicator(progress = { if (s.bufferedSeconds > 0) (s.positionSeconds / s.bufferedSeconds).coerceIn(0.0, 1.0).toFloat() else 0f }, modifier = Modifier.fillMaxWidth(), color = IOS.blue, trackColor = Color.White.copy(alpha = 0.2f))
                Row(Modifier.fillMaxWidth()) {
                    Text(formatSeconds(s.positionSeconds), color = IOS.secondary, fontSize = 12.sp, modifier = Modifier.weight(1f))
                    Text(formatSeconds(s.bufferedSeconds), color = IOS.secondary, fontSize = 12.sp)
                }
                Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                    IconButton({ app.seekPlayback(-10.0) }) { Icon(Icons.Filled.Replay10, "Retroceder 10 s", tint = Color.White, modifier = Modifier.size(34.dp)) }
                    IconButton({ app.togglePlaybackPause() }) { Icon(if (s.paused) Icons.Filled.PlayArrow else Icons.Filled.Pause, if (s.paused) "Reanudar" else "Pausa", tint = Color.White, modifier = Modifier.size(48.dp)) }
                    IconButton({ app.seekPlayback(10.0) }) { Icon(Icons.Filled.Forward10, "Avanzar 10 s", tint = Color.White, modifier = Modifier.size(34.dp)) }
                }
            }
        }
    }
}

private fun formatMs(ms: Long): String {
    val total = (ms / 1000).toInt().coerceAtLeast(0)
    return String.format(Locale.US, "%d:%02d", total / 60, total % 60)
}
private fun formatSeconds(seconds: Double): String = formatMs((seconds * 1000).toLong())
private fun formatGB(bytes: Long): String = String.format(Locale.US, "%.2f GB", bytes / 1_000_000_000.0)
private fun formatBytes(bytes: Long): String {
    val gb = bytes / (1024.0 * 1024.0 * 1024.0)
    return if (gb >= 1) String.format(Locale.US, "%.1f GB", gb) else String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
}
private fun sameDay(ts: Long, dayStart: Long?): Boolean {
    if (dayStart == null) return false
    val cal = java.util.Calendar.getInstance().apply { timeInMillis = ts; set(java.util.Calendar.HOUR_OF_DAY, 0); set(java.util.Calendar.MINUTE, 0); set(java.util.Calendar.SECOND, 0); set(java.util.Calendar.MILLISECOND, 0) }
    return cal.timeInMillis == dayStart
}
