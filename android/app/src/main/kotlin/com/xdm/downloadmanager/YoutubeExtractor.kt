package com.xdm.downloadmanager

import android.util.Log
import org.schabi.newpipe.extractor.NewPipe
import org.schabi.newpipe.extractor.Page
import org.schabi.newpipe.extractor.ServiceList
import org.schabi.newpipe.extractor.downloader.Downloader
import org.schabi.newpipe.extractor.downloader.Request
import org.schabi.newpipe.extractor.downloader.Response
import org.schabi.newpipe.extractor.stream.AudioStream
import org.schabi.newpipe.extractor.stream.StreamInfoItem
import org.schabi.newpipe.extractor.stream.VideoStream
import java.io.BufferedReader
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.UUID

/** Android-only native bridge around NewPipe Extractor (no external backend). */
object YoutubeExtractor {
    @Volatile
    private var initialized = false

    private val playlistPages = object : LinkedHashMap<String, Page>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Page>?): Boolean {
            return size > 50
        }
    }

    private fun isValidHttpUrl(url: String): Boolean {
        if (!url.startsWith("http://") && !url.startsWith("https://")) {
            Log.w("DMX", "YoutubeExtractor rejected non-HTTP URL")
            return false
        }
        val lowerUrl = url.lowercase()
        if (lowerUrl.contains("javascript:") || lowerUrl.contains("data:")) {
            Log.w("DMX", "YoutubeExtractor rejected suspicious URL")
            return false
        }
        return true
    }

    private fun extractYoutubeId(url: String): String {
        val patterns = listOf(
            Regex("""[?&]v=([a-zA-Z0-9_-]{11})"""),
            Regex("""youtu\.be/([a-zA-Z0-9_-]{11})"""),
            Regex("""youtube\.com/shorts/([a-zA-Z0-9_-]{11})"""),
            Regex("""youtube\.com/embed/([a-zA-Z0-9_-]{11})"""),
            Regex("""youtube\.com/live/([a-zA-Z0-9_-]{11})"""),
        )
        for (pattern in patterns) {
            val match = pattern.find(url)
            if (match != null) return match.groupValues[1]
        }
        return ""
    }

    fun getStreams(url: String, cookies: String? = null): List<Map<String, Any>> {
        if (!isValidHttpUrl(url)) return emptyList()

        ensureInitialized()
        NewPipeHttpDownloader.requestCookies.set(cookies?.takeIf { it.isNotBlank() })
        try {
            return getStreamsInternal(url)
        } finally {
            NewPipeHttpDownloader.requestCookies.remove()
        }
    }

    private fun getStreamsInternal(url: String): List<Map<String, Any>> {
        val service = try {
            NewPipe.getServiceByUrl(url)
        } catch (_: Exception) {
            ServiceList.YouTube
        }
        val extractor = service.getStreamExtractor(url)
        extractor.fetchPage()

        val title = extractor.name.orEmpty()
        val thumbnailUrl = extractor.thumbnails.maxByOrNull { it.width }?.url.orEmpty()
        val duration = extractor.length.coerceAtLeast(0L)
        val streams = mutableListOf<Map<String, Any>>()

        extractor.videoStreams.orEmpty().forEach { stream ->
            streams += stream.toMap(title, "muxed", thumbnailUrl, duration)
        }

        val audioStreams = extractor.audioStreams.orEmpty()
        audioStreams.forEach { stream ->
            streams += stream.toMap(title, thumbnailUrl, duration)
        }

        val sortedAudio = audioStreams.sortedByDescending { it.bitrate }

        extractor.videoOnlyStreams.orEmpty().forEach { stream ->
            streams += stream.toMap(title, "video_only", thumbnailUrl, duration)
            if (sortedAudio.isNotEmpty()) {
                val res = stream.getResolution().orEmpty()
                val resNum = res.replace(Regex("[^0-9]"), "").toIntOrNull() ?: 0
                val vExt = (stream.format?.suffix ?: "mp4").lowercase()
                val compatible = sortedAudio.filter { a ->
                    val aExt = (a.format?.suffix ?: "").lowercase()
                    when (vExt) {
                        "mp4" -> aExt == "m4a" || aExt == "mp4" || aExt == "aac"
                        "webm" -> aExt == "webm" || aExt == "opus"
                        else -> true
                    }
                }
                val audioPool = if (compatible.isNotEmpty()) compatible else sortedAudio
                val bestAudio = audioPool.first()
                val secondBestAudio = if (audioPool.size > 1) audioPool[1] else bestAudio
                val selectedAudio = if (resNum >= 720) bestAudio else secondBestAudio
                val audioLabel = if (resNum >= 720) "Best" else "Standard"

                val videoSize = (stream.itagItem?.contentLength ?: 0L).coerceAtLeast(0L)
                val audioSize = (selectedAudio.itagItem?.contentLength ?: 0L).coerceAtLeast(0L)
                streams += stream.toMap(title, "combined", thumbnailUrl, duration).toMutableMap().apply {
                    put("label", "Video: $res + Audio ($audioLabel)")
                    put("type", "combined")
                    put("audioSrc", selectedAudio.content)
                    put("size", videoSize + audioSize)
                    put("videoSize", videoSize)
                    put("audioSize", audioSize)
                    put("audioExt", selectedAudio.format?.suffix ?: "m4a")
                    val audioItag = selectedAudio.itagItem?.id ?: -1
                    if (audioItag > 0) {
                        put("audioItag", audioItag)
                    }
                }
            }
        }
        return streams
    }

    fun getPlaylistDetails(url: String, pageToken: String? = null): Map<String, Any?> {
        if (!isValidHttpUrl(url)) {
            throw IllegalArgumentException("Invalid playlist URL")
        }

        ensureInitialized()
        val service = try {
            NewPipe.getServiceByUrl(url)
        } catch (_: Exception) {
            ServiceList.YouTube
        }
        val extractor = service.getPlaylistExtractor(url)
        extractor.fetchPage()

        val page = if (!pageToken.isNullOrBlank()) {
            val nextPage = synchronized(playlistPages) { playlistPages[pageToken] }
                ?: throw IllegalStateException("Playlist page token expired or not found")
            extractor.getPage(nextPage)
        } else {
            extractor.initialPage
        }

        val nextToken = if (page.hasNextPage() && page.nextPage != null) {
            UUID.randomUUID().toString().also { token ->
                synchronized(playlistPages) {
                    playlistPages[token] = page.nextPage!!
                }
            }
        } else {
            null
        }

        val info = mapOf(
            "title" to extractor.name.orEmpty(),
            "author" to extractor.uploaderName.orEmpty(),
            "videoCount" to extractor.streamCount.coerceAtLeast(0L).toInt(),
            "thumbnailUrl" to extractor.thumbnails.maxByOrNull { it.width }?.url.orEmpty(),
        )

        val videos = page.items.orEmpty().map { item ->
            val itemUrl = item.url.orEmpty()
            val videoId = extractYoutubeId(itemUrl)
            val thumb = item.thumbnails.maxByOrNull { it.width }?.url
                ?: if (videoId.isNotEmpty()) "https://img.youtube.com/vi/$videoId/hqdefault.jpg" else ""
            mapOf(
                "id" to videoId,
                "title" to item.name.orEmpty(),
                "url" to itemUrl,
                "thumbnailUrl" to thumb,
                "duration" to item.duration.coerceAtLeast(0L).toInt(),
                "author" to item.uploaderName.orEmpty(),
            )
        }

        return mapOf(
            "info" to info,
            "videos" to videos,
            "nextPageToken" to nextToken,
        )
    }

    fun search(query: String): List<Map<String, Any>> {
        if (query.isBlank()) return emptyList()

        ensureInitialized()
        val extractor = ServiceList.YouTube.getSearchExtractor(query)
        extractor.fetchPage()

        return extractor.initialPage.items.orEmpty()
            .filterIsInstance<StreamInfoItem>()
            .map { item ->
                val itemUrl = item.url.orEmpty()
                val videoId = extractYoutubeId(itemUrl)
                val thumb = item.thumbnails.maxByOrNull { it.width }?.url
                    ?: if (videoId.isNotEmpty()) "https://img.youtube.com/vi/$videoId/hqdefault.jpg" else ""
                mapOf(
                    "id" to videoId,
                    "title" to item.name.orEmpty(),
                    "url" to itemUrl,
                    "thumbnailUrl" to thumb,
                    "duration" to item.duration.coerceAtLeast(0L).toInt(),
                    "author" to item.uploaderName.orEmpty(),
                )
            }
    }

    private fun ensureInitialized() {
        if (initialized) return
        synchronized(this) {
            if (!initialized) {
                NewPipe.init(NewPipeHttpDownloader())
                initialized = true
            }
        }
    }

    private fun VideoStream.toMap(
        title: String,
        type: String,
        thumbnailUrl: String,
        duration: Long,
    ): Map<String, Any> {
        val res = getResolution().orEmpty()
        val bytes = (itagItem?.contentLength ?: 0L).coerceAtLeast(0L)
        val map = mutableMapOf<String, Any>(
            "src" to content,
            "label" to if (type == "muxed") "Video: $res (Muxed)" else "Video Only: ($res)",
            "size" to bytes,
            "ext" to (format?.suffix ?: "mp4"),
            "format" to (format?.name ?: ""),
            "title" to title,
            "thumbnailUrl" to thumbnailUrl,
            "duration" to duration,
            "quality" to res,
            "type" to type,
            "videoSize" to bytes,
        )
        val id = itagItem?.id ?: -1
        if (id > 0) {
            map["itag"] = id
        }
        return map
    }

    private fun AudioStream.toMap(
        title: String,
        thumbnailUrl: String,
        duration: Long,
    ): Map<String, Any> {
        val bytes = (itagItem?.contentLength ?: 0L).coerceAtLeast(0L)
        val kbps = (bitrate / 1000).coerceAtLeast(0)
        val map = mutableMapOf<String, Any>(
            "src" to content,
            "label" to "Audio Only: ($kbps Kbps)",
            "size" to bytes,
            "ext" to (format?.suffix ?: "m4a"),
            "format" to (format?.name ?: ""),
            "title" to title,
            "thumbnailUrl" to thumbnailUrl,
            "duration" to duration,
            "quality" to "${kbps}kbps",
            "bitrate" to bitrate,
            "type" to "audio",
        )
        val id = itagItem?.id ?: -1
        if (id > 0) {
            map["itag"] = id
        }
        return map
    }
}

/** Small HTTP implementation required by NewPipe Extractor. */
private class NewPipeHttpDownloader : Downloader() {
    companion object {
        val requestCookies: ThreadLocal<String?> = ThreadLocal()
    }

    override fun execute(request: Request): Response {
        val connection = (URL(request.url()).openConnection() as HttpURLConnection).apply {
            instanceFollowRedirects = true
            requestMethod = request.httpMethod()
            connectTimeout = 20_000
            readTimeout = 30_000
            setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/124.0 Mobile Safari/537.36")
            val hasRequestCookie = request.headers().keys.any { it.equals("Cookie", ignoreCase = true) }
            val cookieHeader = requestCookies.get()
            if (!hasRequestCookie && !cookieHeader.isNullOrBlank()) {
                val host = URL(request.url()).host.lowercase()
                if (host == "youtube.com" || host.endsWith(".youtube.com") || host == "youtu.be" || host.endsWith(".googlevideo.com")) {
                    setRequestProperty("Cookie", cookieHeader)
                }
            }
            request.headers().forEach { (name, values) ->
                values.forEach { value -> addRequestProperty(name, value) }
            }
        }
        try {
            val body = request.dataToSend()
            if (body != null && body.isNotEmpty()) {
                connection.doOutput = true
                connection.outputStream.use { output: OutputStream -> output.write(body) }
            }
            val code = connection.responseCode
            val stream = if (code >= 400) connection.errorStream else connection.inputStream
            val responseBody = stream?.bufferedReader(StandardCharsets.UTF_8)?.use(BufferedReader::readText).orEmpty()
            val headers = connection.headerFields
                .filterKeys { it != null }
                .mapKeys { it.key!! }
                .mapValues { it.value ?: emptyList() }
            return Response(code, connection.responseMessage.orEmpty(), headers, responseBody, connection.url.toString())
        } finally {
            connection.disconnect()
        }
    }
}