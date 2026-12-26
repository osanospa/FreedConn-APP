package com.gentleai.r1plus.android

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale

data class GpCommand(val group: Int, val command: Int)
data class GpReply(val command: GpCommand, val payload: ByteArray)
class GpDeviceError(val code: Int) : Exception("Device returned error $code")
class GpProtocolError(message: String) : Exception(message)

object GpCodec {
    val MAGIC = "GPSOCKET".toByteArray(Charsets.US_ASCII)
    const val REPLY_MODE = 2
    const val ERROR_MODE = 3
    const val MAX_PAYLOAD = 8 * 1024 * 1024

    fun encodeRequest(group: Int, command: Int, payload: ByteArray = ByteArray(0)): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(MAGIC)
        out.write(u16(1))
        out.write(group and 0xff)
        out.write(command and 0xff)
        out.write(payload)
        return out.toByteArray()
    }

    fun readReply(input: InputStream, expected: GpCommand? = null): GpReply {
        val header = readExactly(input, 12)
        if (!header.copyOfRange(0, 8).contentEquals(MAGIC)) throw GpProtocolError("Invalid GPSOCKET signature")
        val mode = le16(header, 8)
        val command = GpCommand(header[10].toInt() and 0xff, header[11].toInt() and 0xff)
        if (expected != null && expected != command) throw GpProtocolError("Unexpected GPSOCKET command")
        if (mode == ERROR_MODE) {
            val body = readExactly(input, 4)
            throw GpDeviceError(le32(body, 0).toInt())
        }
        if (mode != REPLY_MODE) throw GpProtocolError("Invalid GPSOCKET reply mode")
        val trailer = readExactly(input, 2)
        val length = le16(trailer, 0)
        if (length > MAX_PAYLOAD) throw GpProtocolError("Reply too large")
        val payload = readExactly(input, length)
        return GpReply(command, payload)
    }

    fun readExactly(input: InputStream, count: Int): ByteArray {
        val data = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val read = input.read(data, offset, count - offset)
            if (read < 0) throw java.io.EOFException("Connection closed")
            offset += read
        }
        return data
    }

    fun u16(value: Int): ByteArray = byteArrayOf((value and 0xff).toByte(), ((value ushr 8) and 0xff).toByte())
    fun u16le(value: Int): ByteArray = u16(value)
    fun u32le(value: Long): ByteArray = byteArrayOf(
        (value and 0xff).toByte(), ((value ushr 8) and 0xff).toByte(),
        ((value ushr 16) and 0xff).toByte(), ((value ushr 24) and 0xff).toByte()
    )
    fun le16(data: ByteArray, offset: Int): Int = (data[offset].toInt() and 0xff) or ((data[offset + 1].toInt() and 0xff) shl 8)
    fun le32(data: ByteArray, offset: Int): Long =
        (data[offset].toLong() and 0xff) or ((data[offset + 1].toLong() and 0xff) shl 8) or
            ((data[offset + 2].toLong() and 0xff) shl 16) or ((data[offset + 3].toLong() and 0xff) shl 24)

    fun hex(bytes: ByteArray): String = bytes.joinToString("") { String.format(Locale.US, "%02x", it) }
    fun displayValue(bytes: ByteArray): String {
        var end = bytes.size
        while (end > 0 && bytes[end - 1].toInt() == 0) end--
        val trimmed = bytes.copyOfRange(0, end)
        val text = String(trimmed, Charsets.UTF_8)
        return if (text.all { it.code in 0x20..0x7e }) text else "0x" + hex(trimmed)
    }
}

data class DeviceSettingOption(val name: String, val wireValue: ByteArray)
data class DeviceSetting(val id: Long, val name: String, val options: List<DeviceSettingOption>) {
    val allowedValues get() = options.map { it.name }
    fun displayValue(raw: ByteArray): String {
        options.firstOrNull { it.wireValue.contentEquals(raw) }?.let { return it.name }
        val trimmed = raw.trimTrailingNul()
        return options.firstOrNull { it.wireValue.contentEquals(trimmed) }?.name ?: GpCodec.displayValue(trimmed)
    }
    fun wireValue(name: String): ByteArray? = options.firstOrNull { it.name == name }?.wireValue
}
fun ByteArray.trimTrailingNul(): ByteArray {
    var end = size
    while (end > 0 && this[end - 1].toInt() == 0) end--
    return copyOfRange(0, end)
}

object MenuParser {
    fun parse(bytes: ByteArray): List<DeviceSetting> {
        val factory = javax.xml.parsers.DocumentBuilderFactory.newInstance()
        factory.isNamespaceAware = false
        val doc = factory.newDocumentBuilder().parse(bytes.inputStream())
        val nodes = doc.getElementsByTagName("Setting")
        val settings = mutableListOf<DeviceSetting>()
        val seen = mutableSetOf<Long>()
        for (i in 0 until nodes.length) {
            val node = nodes.item(i) as? org.w3c.dom.Element ?: continue
            var id: Long? = null
            var name = ""
            val options = mutableListOf<DeviceSettingOption>()
            val children = node.childNodes
            for (j in 0 until children.length) {
                val child = children.item(j) as? org.w3c.dom.Element ?: continue
                when (child.tagName.lowercase(Locale.US)) {
                    "name" -> name = child.textContent.trim()
                    "id" -> id = parseDeviceId(child.textContent.trim())
                    "values" -> {
                        val values = child.getElementsByTagName("Value")
                        for (k in 0 until values.length) {
                            val valueEl = values.item(k) as? org.w3c.dom.Element ?: continue
                            var optionName = ""
                            var optionId: ByteArray? = null
                            val valueChildren = valueEl.childNodes
                            for (m in 0 until valueChildren.length) {
                                val vc = valueChildren.item(m) as? org.w3c.dom.Element ?: continue
                                when (vc.tagName.lowercase(Locale.US)) {
                                    "name" -> optionName = vc.textContent.trim()
                                    "id" -> optionId = parseWire(vc.textContent.trim())
                                }
                            }
                            if (optionName.isNotEmpty() && optionId != null) options.add(DeviceSettingOption(optionName, optionId!!))
                        }
                    }
                }
            }
            val parsedId = id ?: throw GpProtocolError("Invalid Menu XML")
            if (!seen.add(parsedId)) throw GpProtocolError("Duplicate Menu setting")
            settings.add(DeviceSetting(parsedId, name.ifEmpty { "Setting 0x${parsedId.toString(16)}" }, options))
        }
        if (settings.isEmpty()) throw GpProtocolError("Invalid Menu XML")
        return settings
    }

    private fun parseDeviceId(text: String): Long? {
        val t = text.trim()
        return try {
            if (t.lowercase().startsWith("0x")) t.substring(2).toLong(16) else t.toLong(10)
        } catch (_: Exception) { null }
    }

    private fun parseWire(text: String): ByteArray? {
        val t = text.trim()
        if (t.lowercase().startsWith("0x")) {
            var h = t.substring(2)
            if (h.isEmpty() || h.any { it.digitToIntOrNull(16) == null }) return null
            if (h.length % 2 == 1) h = "0$h"
            return h.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        }
        return t.toIntOrNull()?.takeIf { it in 0..255 }?.let { byteArrayOf(it.toByte()) }
    }
}

data class SettingDescriptor(val id: Long, val title: String, val help: String, val category: String, val writable: Boolean = true)

object SettingPolicy {
    val descriptors = listOf(
        SettingDescriptor(0x000, "Resolución de video", "Elige la resolución de grabación de la cámara. Afecta el tamaño de los archivos y la nitidez.", "Grabación"),
        SettingDescriptor(0x001, "Exposición", "Ajusta la luminosidad de la imagen. Valores positivos aclaran la escena.", "Grabación"),
        SettingDescriptor(0x002, "Detección de movimiento", "Activa la grabación o marca cuando detecta movimiento.", "Grabación"),
        SettingDescriptor(0x003, "Grabación en bucle", "Sobrescribe las grabaciones más antiguas cuando la tarjeta se llena.", "Grabación"),
        SettingDescriptor(0x004, "Rango dinámico amplio", "Equilibra zonas claras y oscuras en escenas con mucho contraste.", "Grabación"),
        SettingDescriptor(0x005, "Audio de grabación", "Incluye sonido en las grabaciones cuando está disponible.", "Grabación"),
        SettingDescriptor(0x006, "Marca de fecha", "Muestra la fecha y hora impresa en el video.", "Grabación"),
        SettingDescriptor(0x007, "G-Sensor", "Ajusta la sensibilidad a impactos para proteger archivos.", "Grabación"),
        SettingDescriptor(0x100, "Resolución de foto", "Define el tamaño de las fotos capturadas.", "Foto"),
        SettingDescriptor(0x102, "Calidad de foto", "Elige el nivel de compresión de las fotos.", "Foto"),
        SettingDescriptor(0x103, "Secuencia", "Toma una ráfaga de fotos automáticamente.", "Foto"),
        SettingDescriptor(0x104, "Nitidez", "Ajusta el contraste de bordes de la imagen.", "Foto"),
        SettingDescriptor(0x105, "ISO", "Sensibilidad del sensor a la luz.", "Foto"),
        SettingDescriptor(0x106, "Anti-vibración", "Compensa pequeñas vibraciones al capturar.", "Foto"),
        SettingDescriptor(0x108, "Balance de blancos", "Corrige el color según la iluminación.", "Foto"),
        SettingDescriptor(0x200, "Frecuencia", "Elige 50 o 60 Hz según la red eléctrica para evitar parpadeo.", "Sistema"),
        SettingDescriptor(0x204, "Sonido de aviso", "Activa los pitidos de la cámara.", "Sistema"),
        SettingDescriptor(0x205, "Formato de fecha", "Formato usado para la fecha en pantalla y archivos.", "Sistema"),
        SettingDescriptor(0x209, "Versión", "Versión de firmware informada por la cámara (solo lectura).", "Sistema", writable = false)
    )
    val writableIds = descriptors.filter { it.writable }.map { it.id }.toSet()
    fun expose(menu: List<DeviceSetting>): List<DeviceSetting> {
        val byId = menu.associateBy { it.id }
        return descriptors.mapNotNull { d -> byId[d.id]?.let { DeviceSetting(d.id, d.title, it.options) } }
    }
}

data class RemoteItem(
    val listingIndex: Int,
    val fileNum: Int,
    val kind: Int,
    val name: String,
    val timestamp: Long,
    val sizeBytes: Long,
    val isVideo: Boolean
) {
    val id get() = "remote-$fileNum-$name"
    val extensionByte get() = when (kind) { 0, 0x41 -> 0x41; 0x4A -> 0x4A; 0x53 -> 0x53; else -> 0x41 }
}

// RTP JPEG (RFC 2435) assembler ported from iOS
data class MjpegFrame(val jpeg: ByteArray, val width: Int, val height: Int, val timestamp: Long)
private data class RtpJpegPacket(
    val seq: Int, val ts: Long, val ssrc: Long, val marker: Boolean, val offset: Int,
    val jpegType: Int, val quality: Int, val width: Int, val height: Int,
    val restartInterval: Int?, val tables: ByteArray?, val fragment: ByteArray
)
private data class PendingFrame(
    var ts: Long, var ssrc: Long, var nextSeq: Int, var scan: ByteArrayOutputStream,
    val jpegType: Int, val quality: Int, val width: Int, val height: Int,
    val restartInterval: Int?, val tables: ByteArray, val startedAt: Long
)
class RtpJpegAssembler {
    private var pending: PendingFrame? = null
    private var awaiting = false

    fun ingest(data: ByteArray, payloadType: Int): MjpegFrame? {
        val packet = parsePacket(data, payloadType) ?: return null
        val now = System.currentTimeMillis()
        if (packet.offset == 0) {
            val tables = tables(packet)
            val frame = PendingFrame(packet.ts, packet.ssrc, (packet.seq + 1) and 0xffff, ByteArrayOutputStream(), packet.jpegType, packet.quality, packet.width, packet.height, packet.restartInterval, tables, now)
            frame.scan.write(packet.fragment)
            pending = frame
            awaiting = false
        } else {
            if (awaiting) return null
            val frame = pending ?: return null
            if (frame.ts != packet.ts || frame.ssrc != packet.ssrc) { pending = null; awaiting = true; return null }
            if (frame.nextSeq != packet.seq || frame.scan.size() != packet.offset) { pending = null; awaiting = true; return null }
            if (packet.tables != null) { pending = null; awaiting = true; return null }
            if (now - frame.startedAt > 2000) { pending = null; awaiting = true; return null }
            frame.scan.write(packet.fragment)
            frame.nextSeq = (packet.seq + 1) and 0xffff
            pending = frame
        }
        val frame = pending ?: return null
        if (frame.scan.size() > 4 * 1024 * 1024) { pending = null; awaiting = true; return null }
        if (!packet.marker) return null
        pending = null; awaiting = false
        val scan = frame.scan.toByteArray()
        val complete = scan.size >= 4 && (scan[0].toInt() and 0xff) == 0xff && (scan[1].toInt() and 0xff) == 0xd8 &&
            (scan[scan.size - 2].toInt() and 0xff) == 0xff && (scan[scan.size - 1].toInt() and 0xff) == 0xd9
        val jpeg = if (complete) scan else buildJpeg(frame, scan)
        return MjpegFrame(jpeg, frame.width, frame.height, frame.ts)
    }

    fun reset() { pending = null; awaiting = false }

    private fun tables(p: RtpJpegPacket): ByteArray {
        val explicit = p.tables
        if (explicit != null) return if (explicit.size == 64) explicit + explicit else explicit
        return generateTables(p.quality)
    }

    private fun buildJpeg(frame: PendingFrame, scan: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0xff.toByte(), 0xd8.toByte()))
        appendSegment(out, 0xdb, byteArrayOf(0) + frame.tables.copyOfRange(0, 64))
        appendSegment(out, 0xdb, byteArrayOf(1) + frame.tables.copyOfRange(frame.tables.size - 64, frame.tables.size))
        appendSegment(out, 0xc4, byteArrayOf(0x00) + DC_LUMA_BITS + Array(12) { it.toByte() }.toByteArray())
        appendSegment(out, 0xc4, byteArrayOf(0x10) + AC_LUMA_BITS + AC_LUMA_VALUES)
        appendSegment(out, 0xc4, byteArrayOf(0x01) + DC_CHROMA_BITS + Array(12) { it.toByte() }.toByteArray())
        appendSegment(out, 0xc4, byteArrayOf(0x11) + AC_CHROMA_BITS + AC_CHROMA_VALUES)
        val sof = ByteArrayOutputStream()
        sof.write(byteArrayOf(8, (frame.height shr 8).toByte(), (frame.height and 0xff).toByte(), (frame.width shr 8).toByte(), (frame.width and 0xff).toByte(), 3))
        sof.write(byteArrayOf(1, (if (frame.jpegType and 0x3f == 0) 0x21 else 0x22).toByte(), 0, 2, 0x11, 1, 3, 0x11, 1))
        appendSegment(out, 0xc0, sof.toByteArray())
        frame.restartInterval?.let { appendSegment(out, 0xdd, byteArrayOf((it shr 8).toByte(), (it and 0xff).toByte())) }
        appendSegment(out, 0xda, byteArrayOf(3, 1, 0, 2, 0x11, 3, 0x11, 0, 63, 0))
        out.write(scan)
        out.write(byteArrayOf(0xff.toByte(), 0xd9.toByte()))
        return out.toByteArray()
    }

    private fun appendSegment(out: ByteArrayOutputStream, marker: Int, payload: ByteArray) {
        val len = payload.size + 2
        out.write(byteArrayOf(0xff.toByte(), marker.toByte(), (len shr 8).toByte(), (len and 0xff).toByte()))
        out.write(payload)
    }

    private fun parsePacket(data: ByteArray, expectedPT: Int): RtpJpegPacket? {
        if (data.size < 20 || (data[0].toInt() and 0xc0) != 0x80) return null
        val hasPadding = (data[0].toInt() and 0x20) != 0
        val hasExtension = (data[0].toInt() and 0x10) != 0
        val csrc = data[0].toInt() and 0x0f
        val pt = data[1].toInt() and 0x7f
        if (pt != expectedPT) return null
        var i = 12 + csrc * 4
        if (i > data.size) return null
        if (hasExtension) {
            if (i + 4 > data.size) return null
            i += 4 + ((data[i + 2].toInt() and 0xff) shl 8 or (data[i + 3].toInt() and 0xff)) * 4
        }
        if (i + 8 > data.size) return null
        val offset = ((data[i + 1].toInt() and 0xff) shl 16) or ((data[i + 2].toInt() and 0xff) shl 8) or (data[i + 3].toInt() and 0xff)
        val jpegType = data[i + 4].toInt() and 0xff
        val quality = data[i + 5].toInt() and 0xff
        val width = if (data[i + 6].toInt() == 0) 2048 else (data[i + 6].toInt() and 0xff) * 8
        val height = if (data[i + 7].toInt() == 0) 2048 else (data[i + 7].toInt() and 0xff) * 8
        i += 8
        if (jpegType != 0 && jpegType != 1 && jpegType != 64 && jpegType != 65) return null
        if (quality !in 1..99 && quality < 128) return null
        var restart: Int? = null
        if (jpegType >= 64) {
            if (i + 4 > data.size) return null
            val interval = ((data[i].toInt() and 0xff) shl 8) or (data[i + 1].toInt() and 0xff)
            if (interval == 0) return null
            restart = interval; i += 4
        }
        var tables: ByteArray? = null
        if (quality >= 128 && offset == 0) {
            if (i + 4 > data.size) return null
            val len = ((data[i + 2].toInt() and 0xff) shl 8) or (data[i + 3].toInt() and 0xff)
            i += 4
            if (i + len > data.size || (len != 64 && len != 128)) return null
            tables = data.copyOfRange(i, i + len); i += len
        }
        var end = data.size
        if (hasPadding) {
            val pad = data[data.size - 1].toInt()
            if (pad <= 0 || pad > end - i) return null
            end -= pad
        }
        if (i >= end) return null
        val seq = ((data[2].toInt() and 0xff) shl 8) or (data[3].toInt() and 0xff)
        val ts = ((data[4].toLong() and 0xff) shl 24) or ((data[5].toLong() and 0xff) shl 16) or ((data[6].toLong() and 0xff) shl 8) or (data[7].toLong() and 0xff)
        val ssrc = ((data[8].toLong() and 0xff) shl 24) or ((data[9].toLong() and 0xff) shl 16) or ((data[10].toLong() and 0xff) shl 8) or (data[11].toLong() and 0xff)
        return RtpJpegPacket(seq, ts, ssrc, (data[1].toInt() and 0x80) != 0, offset, jpegType, quality, width, height, restart, tables, data.copyOfRange(i, end))
    }

    companion object {
        private val LUMA_Q = intArrayOf(16,11,10,16,24,40,51,61,12,12,14,19,26,58,60,55,14,13,16,24,40,57,69,56,14,17,22,29,51,87,80,62,18,22,37,56,68,109,103,77,24,35,55,64,81,104,113,92,49,64,78,87,103,121,120,101,72,92,95,98,112,100,103,99)
        private val CHROMA_Q = intArrayOf(17,18,24,47,99,99,99,99,18,21,26,66,99,99,99,99,24,26,56,99,99,99,99,99,47,66,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99)
        private val DC_LUMA_BITS = byteArrayOf(0,1,5,1,1,1,1,1,1,0,0,0,0,0,0,0)
        private val DC_CHROMA_BITS = byteArrayOf(0,3,1,1,1,1,1,1,1,1,1,0,0,0,0,0)
        private val AC_LUMA_BITS = byteArrayOf(0,2,1,3,3,2,4,3,5,5,4,4,0,0,1,125.toByte())
        private val AC_CHROMA_BITS = byteArrayOf(0,2,1,2,4,4,3,4,7,5,4,4,0,1,2,119)
        private val AC_LUMA_VALUES = byteArrayOf(1,2,3,0,4,17,5,18,33,49,65,6,19,81,97,7,34,113,20,50,129.toByte(),145.toByte(),161.toByte(),8,35,66,177.toByte(),193.toByte(),21,82,209.toByte(),240.toByte(),36,51,98,114,130.toByte(),9,10,22,23,24,25,26,37,38,39,40,41,42,52,53,54,55,56,57,58,67,68,69,70,71,72,73,74,83,84,85,86,87,88,89,90,99,100,101,102,103,104,105,106,115,116,117,118,119,120,121,122,131.toByte(),132.toByte(),133.toByte(),134.toByte(),135.toByte(),136.toByte(),137.toByte(),138.toByte(),146.toByte(),147.toByte(),148.toByte(),149.toByte(),150.toByte(),151.toByte(),152.toByte(),153.toByte(),154.toByte(),162.toByte(),163.toByte(),164.toByte(),165.toByte(),166.toByte(),167.toByte(),168.toByte(),169.toByte(),170.toByte(),178.toByte(),179.toByte(),180.toByte(),181.toByte(),182.toByte(),183.toByte(),184.toByte(),185.toByte(),186.toByte(),194.toByte(),195.toByte(),196.toByte(),197.toByte(),198.toByte(),199.toByte(),200.toByte(),201.toByte(),202.toByte(),210.toByte(),211.toByte(),212.toByte(),213.toByte(),214.toByte(),215.toByte(),216.toByte(),217.toByte(),218.toByte(),225.toByte(),226.toByte(),227.toByte(),228.toByte(),229.toByte(),230.toByte(),231.toByte(),232.toByte(),233.toByte(),234.toByte(),241.toByte(),242.toByte(),243.toByte(),244.toByte(),245.toByte(),246.toByte(),247.toByte(),248.toByte(),249.toByte(),250.toByte())
        private val AC_CHROMA_VALUES = byteArrayOf(0,1,2,3,17,4,5,33,49,6,18,65,81,7,97,113,19,34,50,129.toByte(),8,20,66,145.toByte(),161.toByte(),177.toByte(),193.toByte(),9,35,51,82,240.toByte(),21,98,114,209.toByte(),10,22,36,52,225.toByte(),37,241.toByte(),23,24,25,26,38,39,40,41,42,53,54,55,56,57,58,67,68,69,70,71,72,73,74,83,84,85,86,87,88,89,90,99,100,101,102,103,104,105,106,115,116,117,118,119,120,121,122,130.toByte(),131.toByte(),132.toByte(),133.toByte(),134.toByte(),135.toByte(),136.toByte(),137.toByte(),138.toByte(),146.toByte(),147.toByte(),148.toByte(),149.toByte(),150.toByte(),151.toByte(),152.toByte(),153.toByte(),154.toByte(),162.toByte(),163.toByte(),164.toByte(),165.toByte(),166.toByte(),167.toByte(),168.toByte(),169.toByte(),170.toByte(),178.toByte(),179.toByte(),180.toByte(),181.toByte(),182.toByte(),183.toByte(),184.toByte(),185.toByte(),186.toByte(),194.toByte(),195.toByte(),196.toByte(),197.toByte(),198.toByte(),199.toByte(),200.toByte(),201.toByte(),202.toByte(),210.toByte(),211.toByte(),212.toByte(),213.toByte(),214.toByte(),215.toByte(),216.toByte(),217.toByte(),218.toByte(),226.toByte(),227.toByte(),228.toByte(),229.toByte(),230.toByte(),231.toByte(),232.toByte(),233.toByte(),234.toByte(),242.toByte(),243.toByte(),244.toByte(),245.toByte(),246.toByte(),247.toByte(),248.toByte(),249.toByte(),250.toByte())
        private fun generateTables(quality: Int): ByteArray {
            val q = if (quality !in 1..99) 80 else quality
            val scale = if (q < 50) 5000 / q else 200 - q * 2
            return (LUMA_Q + CHROMA_Q).map { v -> ((v * scale + 50) / 100).coerceIn(1, 255).toByte() }.toByteArray()
        }
    }
}
