package com.gentleai.r1plus.android

import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File

class CoreTest {
    @Test fun codecEncodesMagicAndDecodesReply() {
        val req = GpCodec.encodeRequest(3, 5, byteArrayOf(8, 0))
        assertEquals("GPSOCKET", String(req.copyOfRange(0, 8), Charsets.US_ASCII))
        assertEquals(1, GpCodec.le16(req, 8))
        assertEquals(3, req[10].toInt())
        assertEquals(5, req[11].toInt())
        assertArrayEquals(byteArrayOf(8, 0), req.copyOfRange(12, 14))

        val payload = byteArrayOf(1, 2, 3)
        val packet = GpCodec.MAGIC + GpCodec.u16(2) + byteArrayOf(3, 5) + GpCodec.u16(payload.size) + payload
        val reply = GpCodec.readReply(ByteArrayInputStream(packet), GpCommand(3, 5))
        assertArrayEquals(payload, reply.payload)
    }

    @Test fun codecDecodesDeviceError() {
        val packet = GpCodec.MAGIC + GpCodec.u16(3) + byteArrayOf(3, 5) + GpCodec.u32le((-5).toLong() and 0xffffffffL)
        try {
            GpCodec.readReply(ByteArrayInputStream(packet), GpCommand(3, 5))
            fail("Expected GpDeviceError")
        } catch (e: GpDeviceError) {
            assertEquals(-5, e.code)
        }
    }

    @Test fun menuParserReadsBundledRealMenuAndExposes19Settings() {
        val bytes = File("src/main/assets/CameraMenu.xml").readBytes()
        val parsed = MenuParser.parse(bytes)
        val exposed = SettingPolicy.expose(parsed)
        assertEquals(19, exposed.size)
        assertEquals(18, SettingPolicy.writableIds.size)
        assertFalse(SettingPolicy.writableIds.contains(0x209L))
        assertTrue(SettingPolicy.writableIds.contains(0x205L))
        assertFalse(SettingPolicy.writableIds.contains(0x206L))
        assertFalse(SettingPolicy.writableIds.contains(0x207L))
        assertFalse(SettingPolicy.writableIds.contains(0x300L))
        assertFalse(SettingPolicy.writableIds.contains(0x301L))
        val resolution = exposed.first { it.id == 0x000L }
        assertEquals("1080FHD 1920x1080", resolution.displayValue(byteArrayOf(0)))
        assertEquals("720P 1280x720", resolution.displayValue(byteArrayOf(2)))
    }

    @Test fun rtpJpegAssemblerReturnsCompleteJpeg() {
        val jpeg = byteArrayOf(0xff.toByte(), 0xd8.toByte(), 1, 2, 3, 0xff.toByte(), 0xd9.toByte())
        val rtp = ByteArray(20 + jpeg.size)
        rtp[0] = 0x80.toByte()
        rtp[1] = (0x80 or 26).toByte() // marker + PT 26
        rtp[2] = 0; rtp[3] = 1 // seq
        rtp[12] = 0; rtp[13] = 0; rtp[14] = 0; rtp[15] = 0 // offset 0
        rtp[16] = 0 // type
        rtp[17] = 80 // quality
        rtp[18] = 0; rtp[19] = 0 // 2048 default? width should be 2048; iOS parser uses 0 => 2048
        System.arraycopy(jpeg, 0, rtp, 20, jpeg.size)
        val assembler = RtpJpegAssembler()
        val frame = assembler.ingest(rtp, 26)
        assertNotNull(frame)
        assertArrayEquals(jpeg, frame!!.jpeg)
    }
}
