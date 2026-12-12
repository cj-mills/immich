package app.alextran.immich.embedder

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.media.MediaMetadataRetriever
import android.os.Build
import android.provider.MediaStore
import android.util.Log
import app.alextran.immich.background.BackgroundWorkerApiImpl
import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.EmbeddingEngine
import com.google.ai.edge.litertlm.EmbeddingEngineConfig
import com.google.ai.edge.litertlm.EmbeddingOptions
import com.google.ai.edge.litertlm.InputData
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import kotlin.math.max

private const val TAG = "Embedder"
private const val MODEL_FILE = "embeddinggemma-2-740m.litertlm"
private const val MAX_INPUT_LENGTH = 512
private const val VISION_TOKENS = 70
private const val IMAGE_SIDE = 1024
private const val JPEG_QUALITY = 95

class EmbedderApiImpl(context: Context) : EmbedderApi {
  private val ctx = context.applicationContext

  override fun load() {
    engine()
  }

  override fun embedText(text: String): DoubleArray {
    val vector = engine().computeEmbedding(listOf(InputData.Text(text)), EmbeddingOptions(true)).embedding
    return DoubleArray(vector.size) { vector[it].toDouble() }
  }

  override fun embedItem(id: String, isVideo: Boolean): DoubleArray {
    val engine = engine()
    val jpeg = try {
      val shown = if (isVideo) videoFrame(id.toLong()) else image(id.toLong())
      val encoded = ByteArrayOutputStream()
      shown.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, encoded)
      shown.recycle()
      encoded.toByteArray()
    } catch (e: IOException) {
      throw FlutterError("unreadable-item", e.toString())
    } catch (e: IllegalArgumentException) {
      throw FlutterError("unreadable-item", e.toString())
    }
    val vector =
      engine.computeEmbedding(listOf(InputData.Image(jpeg)), EmbeddingOptions(true, null, null, VISION_TOKENS)).embedding
    return DoubleArray(vector.size) { vector[it].toDouble() }
  }

  override fun isPluggedIn(): Boolean = BackgroundWorkerApiImpl.isPluggedIn(ctx)

  override fun embedOlderItemsWhenPluggedIn() {
    BackgroundWorkerApiImpl.enqueueOlderItemsWorker(ctx)
  }

  private fun image(id: Long): Bitmap {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
      throw UnsupportedOperationException("Embedding an image needs Android 9")
    }
    val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
    return ImageDecoder.decodeBitmap(ImageDecoder.createSource(ctx.contentResolver, uri)) { decoder, info, _ ->
      decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
      val longest = max(info.size.width, info.size.height)
      if (longest > IMAGE_SIDE) {
        decoder.setTargetSize(
          max(1, info.size.width * IMAGE_SIDE / longest),
          max(1, info.size.height * IMAGE_SIDE / longest),
        )
      }
    }
  }

  private fun videoFrame(id: Long): Bitmap {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O_MR1) {
      throw UnsupportedOperationException("Embedding a video needs Android 8.1")
    }
    val uri = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id)
    val retriever = MediaMetadataRetriever()
    try {
      retriever.setDataSource(ctx, uri)
      return retriever.getScaledFrameAtTime(-1, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, IMAGE_SIDE, IMAGE_SIDE)
        ?: throw IOException("The video has no frame to show")
    } catch (e: SecurityException) {
      throw e
    } catch (e: RuntimeException) {
      throw IOException(e)
    } finally {
      retriever.release()
    }
  }

  private companion object {
    private var loaded: EmbeddingEngine? = null
  }

  private fun engine(): EmbeddingEngine = synchronized(EmbedderApiImpl) {
    loaded ?: run {
      val model = File(ctx.getExternalFilesDir(null), MODEL_FILE)
      if (!model.isFile) {
        throw FlutterError("no-model-file", "The model file is not on the phone: ${model.absolutePath}")
      }
      val engine = try {
        start(model, Backend.GPU())
      } catch (e: Exception) {
        Log.w(TAG, "The model did not start on the GPU; starting it on the CPU", e)
        start(model, Backend.CPU())
      }
      loaded = engine
      engine
    }
  }

  private fun start(model: File, backend: Backend): EmbeddingEngine {
    val engine = EmbeddingEngine(
      EmbeddingEngineConfig(
        model.absolutePath,
        backend,
        backend,
        Backend.CPU(),
        ctx.cacheDir.absolutePath,
        null,
        MAX_INPUT_LENGTH,
        VISION_TOKENS,
      )
    )
    try {
      engine.initialize()
    } catch (e: Exception) {
      engine.close()
      throw e
    }
    return engine
  }
}
