package app.alextran.immich.embedder

import android.content.Context
import android.util.Log
import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.EmbeddingEngine
import com.google.ai.edge.litertlm.EmbeddingEngineConfig
import com.google.ai.edge.litertlm.EmbeddingOptions
import com.google.ai.edge.litertlm.InputData
import java.io.File

private const val TAG = "Embedder"
private const val MODEL_FILE = "embeddinggemma-2-740m.litertlm"
private const val MAX_INPUT_LENGTH = 512
private const val VISION_TOKENS = 70

class EmbedderApiImpl(context: Context) : EmbedderApi {
  private val ctx = context.applicationContext

  override fun load() {
    engine()
  }

  override fun embedText(text: String): DoubleArray {
    val vector = engine().computeEmbedding(listOf(InputData.Text(text)), EmbeddingOptions(true)).embedding
    return DoubleArray(vector.size) { vector[it].toDouble() }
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
