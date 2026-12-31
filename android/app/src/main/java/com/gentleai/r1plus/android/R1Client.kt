package com.gentleai.r1plus.android

import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.Locale
import kotlin.concurrent.thread

class PersistentGpSocket(host: String = "192.168.25.1", port: Int = 8081, timeoutMs: Int = 5000) {
    private val socket = Socket()
    private val input: InputStream
    private val output: OutputStream
    init {
        socket.connect(InetSocketAddress(host, port), timeoutMs)
        socket.soTimeout = timeoutMs
        input = BufferedInputStream(socket.getInputStream())
        output = socket.getOutputStream()
    }
    fun exchange(group: Int, command: Int, payload: ByteArray = ByteArray(0)): ByteArray {
        output.write(GpCodec.encodeRequest(group, command, payload)); output.flush()
        return GpCodec.readReply(input, GpCommand(group, command)).payload
    }
    fun close() { try { socket.close() } catch (_: Exception) {} }
}

class R1Client(val host: String = "192.168.25.1") {
    private fun open(timeoutMs: Int = 5000): Socket {
        val s = Socket()
        s.connect(InetSocketAddress(host, 8081), timeoutMs)
        s.soTimeout = timeoutMs
        return s
    }

    fun request(group: Int, command: Int, payload: ByteArray = ByteArray(0), timeoutMs: Int = 5000): ByteArray {
        open(timeoutMs).use { socket ->
            socket.getOutputStream().write(GpCodec.encodeRequest(group, command, payload))
            socket.getOutputStream().flush()
            return GpCodec.readReply(BufferedInputStream(socket.getInputStream()), GpCommand(group, command)).payload
        }
    }

    fun streamed(group: Int, command: Int, payload: ByteArray = ByteArray(0), timeoutMs: Int = 5000): ByteArray {
        open(timeoutMs).use { socket ->
            socket.getOutputStream().write(GpCodec.encodeRequest(group, command, payload))
            socket.getOutputStream().flush()
            val input = BufferedInputStream(socket.getInputStream())
            val out = ByteArrayOutputStream()
            while (true) {
                val reply = GpCodec.readReply(input, GpCommand(group, command))
                if (reply.payload.isEmpty()) break
                if (out.size() + reply.payload.size > 8 * 1024 * 1024) throw GpProtocolError("Menu too large")
                out.write(reply.payload)
            }
            return out.toByteArray()
        }
    }

    fun download(group: Int, command: Int, payload: ByteArray, maxBytes: Long, timeoutMs: Int = 15000, onChunk: (ByteArray) -> Unit): Long {
        var total = 0L
        open(timeoutMs).use { socket ->
            socket.soTimeout = 90000
            socket.getOutputStream().write(GpCodec.encodeRequest(group, command, payload))
            socket.getOutputStream().flush()
            val input = BufferedInputStream(socket.getInputStream())
            while (true) {
                val reply = GpCodec.readReply(input, GpCommand(group, command))
                if (reply.payload.isEmpty()) break
                total += reply.payload.size
                if (total > maxBytes) throw GpProtocolError("Download too large")
                onChunk(reply.payload)
            }
        }
        return total
    }

    fun syncClock(calendar: java.util.Calendar = java.util.Calendar.getInstance()): Boolean {
        val core = ByteArray(17)
        "GPVENDOR".toByteArray(Charsets.US_ASCII).copyInto(core, 0)
        core[8] = 0; core[9] = 0
        val year = calendar.get(java.util.Calendar.YEAR)
        core[10] = (year and 0xff).toByte()
        core[11] = ((year shr 8) and 0xff).toByte()
        core[12] = (calendar.get(java.util.Calendar.MONTH) + 1).toByte()
        core[13] = calendar.get(java.util.Calendar.DAY_OF_MONTH).toByte()
        core[14] = calendar.get(java.util.Calendar.HOUR_OF_DAY).toByte()
        core[15] = calendar.get(java.util.Calendar.MINUTE).toByte()
        core[16] = calendar.get(java.util.Calendar.SECOND).toByte()
        val documented = ByteArray(19)
        documented[0] = 0x11
        documented[1] = 17
        core.copyInto(documented, 2)
        fun send(payload: ByteArray): Boolean {
            return try {
                val session = PersistentGpSocket()
                try {
                    session.exchange(0xFF, 0x00, payload)
                    Thread.sleep(350)
                } finally { session.close() }
                true
            } catch (_: Exception) { false }
        }
        if (send(documented)) return true
        return send(core)
    }

    fun status(): String = String(request(0, 3, timeoutMs = 2000).trimTrailingNul(), Charsets.UTF_8)
    fun setMode(mode: Int) { request(0, 0, byteArrayOf(mode.toByte())) }
    fun restartStreaming() { request(0, 4) }
    fun menu(): ByteArray = streamed(0, 2)
    fun readSetting(id: Long, timeoutMs: Int = 2500): ByteArray = request(4, 0, GpCodec.u32le(id), timeoutMs)
    fun writeSetting(id: Long, value: ByteArray) {
        val payload = ByteArrayOutputStream()
        payload.write(GpCodec.u32le(id))
        payload.write(byteArrayOf(value.size.toByte()))
        payload.write(value)
        request(4, 1, payload.toByteArray())
    }
    fun count(): Int = GpCodec.le16(request(3, 2), 0)
    fun page(start: Int): ByteArray = request(3, 3, byteArrayOf(0, (start and 0xff).toByte(), ((start shr 8) and 0xff).toByte()))

    fun restoreRecordMode(attempts: Int = 6): Boolean {
        for (i in 0 until attempts) {
            try { setMode(0); return true } catch (_: Exception) {
                if (i < attempts - 1) Thread.sleep(minOf(250L * (i + 1), 1500L))
            }
        }
        return false
    }

    fun readListing(): List<RemoteItem> {
        setMode(2)
        try {
            val count = try {
                count()
            } catch (e: Exception) {
                val firstPage = try { page(0) } catch (_: Exception) { null }
                if (firstPage != null && firstPage.size == 1 && firstPage[0].toInt() == 0) return emptyList()
                throw e
            }
            val items = mutableListOf<RemoteItem>()
            var start = 0
            var pages = 0
            while (pages < 200) {
                val payload = page(start)
                if (payload.size == 1 && payload[0].toInt() == 0) break
                if (payload.isEmpty()) break
                val pageCount = payload[0].toInt() and 0xff
                if (pageCount <= 0) break
                for (i in 0 until pageCount) {
                    val off = 1 + i * 13
                    if (off + 13 > payload.size) break
                    val rawKind = payload[off].toInt() and 0xff
                    val fileNum = GpCodec.le16(payload, off + 1)
                    val year = 2000 + (payload[off + 3].toInt() and 0xff)
                    val month = payload[off + 4].toInt() and 0xff
                    val day = payload[off + 5].toInt() and 0xff
                    val hour = payload[off + 6].toInt() and 0xff
                    val minute = payload[off + 7].toInt() and 0xff
                    val second = payload[off + 8].toInt() and 0xff
                    val sizeKb = GpCodec.le32(payload, off + 9)
                    try {
                        val cal = java.util.Calendar.getInstance()
                        cal.set(year, month - 1, day, hour, minute, second)
                        val ts = cal.timeInMillis
                        val isVideo = rawKind == 0 || rawKind == 0x41 || rawKind == 0x53
                        val name = when (rawKind) {
                            0x4A -> String.format(Locale.US, "FILE%04d.JPG", fileNum)
                            0x53 -> String.format(Locale.US, "EMERG%04d.MOV", fileNum)
                            else -> String.format(Locale.US, "FILE%04d.MOV", fileNum)
                        }
                        items.add(RemoteItem(start + i, fileNum, rawKind, name, ts, sizeKb * 1024, isVideo))
                    } catch (_: Exception) {}
                }
                start += pageCount
                pages++
                if (start >= count) break
            }
            return items
        } finally {
            if (restoreRecordMode()) {
                try { restartStreaming() } catch (_: Exception) { }
            } else {
                restoreRecordMode(8)
                try { restartStreaming() } catch (_: Exception) { }
            }
        }
    }

    fun thumbnail(fileNum: Int): ByteArray? {
        return try {
            val out = ByteArrayOutputStream()
            download(3, 4, GpCodec.u16le(fileNum), 512 * 1024, onChunk = { out.write(it) })
            if (out.size() == 0) null else out.toByteArray()
        } catch (_: Exception) { null }
    }

    fun formatCard(): Boolean {
        var entered = false
        try {
            setMode(3)
            entered = true
            Thread.sleep(250)
            val payload = java.io.ByteArrayOutputStream().apply {
                write(GpCodec.u32le(0x207))
                write(1)
                write(0)
            }.toByteArray()
            request(4, 1, payload)
        } catch (_: Exception) {
            if (entered) restoreRecordMode(8)
            return false
        }
        Thread.sleep(2000)
        var responsive = false
        for (attempt in 0 until 60) {
            try {
                val status = request(0, 3)
                if (status.isNotEmpty() && status.any { it.toInt() != 0 }) {
                    responsive = true
                    break
                }
            } catch (_: Exception) { }
            Thread.sleep(2000)
        }
        if (!responsive) {
            restoreRecordMode(8)
            return false
        }
        var restored = restoreRecordMode(8)
        if (restored) {
            try { restartStreaming() } catch (_: Exception) { }
        }
        Thread.sleep(1000)
        var empty = false
        for (attempt in 0 until 10) {
            try {
                setMode(2)
                val items = readListing()
                if (items.isEmpty()) { empty = true; break }
            } catch (_: Exception) { }
            restoreRecordMode(8)
            Thread.sleep(1000)
        }
        restored = restoreRecordMode(8)
        if (restored) { try { restartStreaming() } catch (_: Exception) { } }
        return empty && restored
    }

    fun deleteFiles(fileNums: List<Int>): Set<Int> {
        val acknowledged = mutableSetOf<Int>()
        if (fileNums.isEmpty()) return acknowledged
        var connection: PersistentGpSocket? = null
        var restored = false
        try {
            val session = PersistentGpSocket()
            connection = session
            session.exchange(0, 0, byteArrayOf(2))
            for (fileNum in fileNums) {
                val payload = GpCodec.u16le(fileNum)
                for (cmd in intArrayOf(8)) {
                    try {
                        session.exchange(3, cmd, payload)
                        acknowledged.add(fileNum)
                        break
                    } catch (_: Exception) { }
                }
                Thread.sleep(120)
            }
            for (attempt in 0..7) {
                try {
                    session.exchange(0, 0, byteArrayOf(0))
                    restored = true
                    break
                } catch (_: Exception) {
                    Thread.sleep(minOf(300L * (attempt + 1), 1500L))
                }
            }
            if (restored) {
                try { session.exchange(0, 4) } catch (_: Exception) { }
            }
        } catch (_: Exception) {
        } finally {
            connection?.close()
            if (!restored) restoreRecordMode(8)
        }
        return acknowledged
    }

    fun delete(fileNum: Int): Boolean = deleteFiles(listOf(fileNum)).contains(fileNum)

    private fun readListingNoMode(): List<RemoteItem> {
        // current mode already playback; reuse page reading without mode switch
        val count = count()
        val items = mutableListOf<RemoteItem>()
        var start = 0
        var pages = 0
        while (pages < 200) {
            val payload = page(start)
            if (payload.isEmpty() || (payload.size == 1 && payload[0].toInt() == 0)) break
            val pageCount = payload[0].toInt() and 0xff
            if (pageCount <= 0) break
            for (i in 0 until pageCount) {
                val off = 1 + i * 13
                if (off + 13 > payload.size) break
                val fileNum = GpCodec.le16(payload, off + 1)
                items.add(RemoteItem(start + i, fileNum, 0x41, "", 0, 0, true))
            }
            start += pageCount; pages++
            if (start >= count) break
        }
        return items
    }
}

class RtspSession(private val host: String = "192.168.25.1", private val port: Int = 8080) {
    private var control: Socket? = null
    private var input: InputStream? = null
    private var output: OutputStream? = null
    private var rtpSocket: java.net.DatagramSocket? = null
    private var rtcpSocket: java.net.DatagramSocket? = null
    private var cseq = 0
    private var sessionId: String? = null
    private var payloadType = 26
    private var running = false
    private var keepaliveThread: Thread? = null

    fun start() {
        val socket = Socket()
        socket.connect(InetSocketAddress(host, port), 5000)
        socket.soTimeout = 5000
        control = socket
        input = BufferedInputStream(socket.getInputStream())
        output = socket.getOutputStream()
        val url = "rtsp://$host:$port/?action=stream"
        send("OPTIONS", url).requireOk()
        val describe = send("DESCRIBE", url, mapOf("Accept" to "application/sdp"))
        describe.requireOk()
        val sdp = String(describe.body, Charsets.UTF_8)
        val track = parseSdp(sdp, url)
        payloadType = track.first
        val trackUrl = track.second
        bindPorts()
        val ports = rtpSocket!!.localPort
        val setup = send("SETUP", trackUrl, mapOf("Transport" to "RTP/AVP;unicast;client_port=$ports-${ports + 1}"))
        setup.requireOk()
        sessionId = setup.header("session")?.substringBefore(";")
        if (setup.header("transport")?.contains("interleaved") == true) throw GpProtocolError("TCP interleaved rejected")
        send("PLAY", url, mapOf("Session" to (sessionId ?: ""))).requireOk()
        running = true
        keepaliveThread = thread(isDaemon = true, name = "rtsp-keepalive") {
            while (running) {
                try { Thread.sleep(4000) } catch (_: InterruptedException) { break }
                if (!running) break
                try {
                    synchronized(this) { send("GET_PARAMETER", url, mapOf("Session" to (sessionId ?: ""))) }
                } catch (_: Exception) {}
            }
        }
    }

    fun nextFrame(assembler: RtpJpegAssembler, timeoutMs: Int = 10000): MjpegFrame {
        val s = rtpSocket ?: throw GpProtocolError("RTP not bound")
        s.soTimeout = 1500
        val buf = ByteArray(65536)
        val deadline = System.currentTimeMillis() + timeoutMs
        var consecutiveTimeouts = 0
        while (System.currentTimeMillis() < deadline) {
            try {
                val packet = java.net.DatagramPacket(buf, buf.size)
                s.receive(packet)
                assembler.ingest(packet.data.copyOf(packet.length), payloadType)?.let { return it }
            } catch (_: SocketTimeoutException) {
                consecutiveTimeouts++
                if (consecutiveTimeouts >= 4) throw GpProtocolError("Frame timeout")
            }
        }
        throw GpProtocolError("Frame timeout")
    }

    fun stop() {
        running = false
        keepaliveThread?.interrupt()
        try { if (sessionId != null) synchronized(this) { send("TEARDOWN", "rtsp://$host:$port/?action=stream", mapOf("Session" to (sessionId ?: ""))) } } catch (_: Exception) {}
        try { control?.close() } catch (_: Exception) {}
        try { rtpSocket?.close() } catch (_: Exception) {}
        try { rtcpSocket?.close() } catch (_: Exception) {}
        control = null; rtpSocket = null; rtcpSocket = null; sessionId = null
    }

    private fun bindPorts() {
        var tries = 0
        while (tries < 20) {
            val rtp = java.net.DatagramSocket(0)
            val p = rtp.localPort
            try {
                val rtcp = java.net.DatagramSocket(p + 1)
                rtpSocket = rtp; rtcpSocket = rtcp; return
            } catch (_: Exception) { rtp.close(); tries++ }
        }
        val rtp = java.net.DatagramSocket(0)
        rtpSocket = rtp; rtcpSocket = java.net.DatagramSocket(0)
    }

    private data class Resp(val status: Int, val headers: Map<String, String>, val body: ByteArray) {
        fun header(name: String) = headers[name.lowercase(Locale.US)]
        fun requireOk() { if (status != 200) throw GpProtocolError("RTSP status $status") }
    }

    private fun send(method: String, url: String, headers: Map<String, String> = emptyMap()): Resp {
        val s = control ?: throw GpProtocolError("RTSP not connected")
        val seq = ++cseq
        val sb = StringBuilder()
        sb.append("$method $url RTSP/1.0\r\nCSeq: $seq\r\nUser-Agent: R1PlusAndroid/1.0\r\n")
        headers.forEach { (k, v) -> sb.append("$k: $v\r\n") }
        sb.append("\r\n")
        synchronized(this) {
            output!!.write(sb.toString().toByteArray(Charsets.UTF_8)); output!!.flush()
            val head = ByteArrayOutputStream()
            var state = 0
            while (state < 4) {
                val b = input!!.read()
                if (b < 0) throw GpProtocolError("RTSP closed")
                head.write(b)
                state = when { state == 0 && b == '\r'.code -> 1; state == 1 && b == '\n'.code -> 2; state == 2 && b == '\r'.code -> 3; state == 3 && b == '\n'.code -> 4; else -> if (b == '\r'.code) 1 else 0 }
                if (head.size() > 32 * 1024) throw GpProtocolError("RTSP header too large")
            }
            val text = head.toString("UTF-8")
            val lines = text.split("\r\n")
            val statusParts = lines.first().split(" ")
            val status = statusParts.getOrNull(1)?.toIntOrNull() ?: throw GpProtocolError("Invalid RTSP response")
            val h = mutableMapOf<String, String>()
            lines.drop(1).forEach { line -> line.indexOf(':').takeIf { it > 0 }?.let { h[line.substring(0, it).trim().lowercase(Locale.US)] = line.substring(it + 1).trim() } }
            val len = h["content-length"]?.toIntOrNull() ?: 0
            val body = if (len > 0) GpCodec.readExactly(input!!, len) else ByteArray(0)
            return Resp(status, h, body)
        }
    }

    private fun parseSdp(sdp: String, base: String): Pair<Int, String> {
        var payload = 26
        var control: String? = null
        var video = false
        for (line in sdp.lines()) {
            val l = line.trim()
            if (l.startsWith("m=video")) {
                video = true
                val parts = l.substring(2).split(" ")
                parts.drop(3).firstOrNull()?.toIntOrNull()?.let { payload = it }
            } else if (video && l.startsWith("a=control:")) {
                control = l.substringAfter("a=control:")
            }
        }
        if (!video) throw GpProtocolError("Missing MJPEG track")
        val c = control ?: throw GpProtocolError("Missing control")
        val url = if (c.startsWith("rtsp://")) c else if (c == "*") base else base.substringBefore("?") + "/" + c
        return payload to url
    }
}
