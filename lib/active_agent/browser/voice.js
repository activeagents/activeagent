// Feed mono Float32Array frames from an application-owned audio source.
// The host owns the microphone and decides which transcript events to share.
export class VoiceSession {
  #adapter
  #sampleRate
  #onResult
  #onError
  #model
  #stream
  #loading
  #state = "idle"
  #sequence = 0

  constructor({ adapter, sampleRate = 16000, onResult, onError }) {
    if (!Number.isSafeInteger(sampleRate) || sampleRate <= 0) throw new RangeError("Invalid sample rate")
    if (typeof adapter?.load !== "function") throw new TypeError("Expected a voice adapter")
    if (typeof onResult !== "function" || typeof onError !== "function") {
      throw new TypeError("Expected onResult and onError callbacks")
    }
    this.#adapter = adapter
    this.#sampleRate = sampleRate
    this.#onResult = onResult
    this.#onError = onError
  }

  get state() {
    return this.#state
  }

  async start() {
    if (this.#state !== "idle") throw new Error("Voice session is " + this.#state)
    if (!this.#model) {
      const controller = new AbortController()
      this.#loading = controller
      this.#state = "loading"
      try {
        const model = await this.#adapter.load(controller.signal)
        // A previous start may finish after stop() and a new start().
        if (controller.signal.aborted) {
          model.dispose()
          throw controller.signal.reason
        }
        this.#model = model
      } finally {
        if (this.#loading === controller) {
          this.#loading = null
          this.#state = "idle"
        }
      }
    }
    this.#open()
  }

  #open() {
    let previousPartial = ""
    const stream = this.#model.open({
      sampleRate: this.#sampleRate,
      result: (type, text) => {
        if (this.#stream !== stream || typeof text !== "string") return
        if (type === "partial" && text === previousPartial) return
        previousPartial = type === "partial" ? text : ""
        this.#onResult({ type, text, sequence: ++this.#sequence })
      },
      error: (error) => {
        if (this.#stream !== stream) return
        this.stop()
        this.#onError(error)
      }
    })
    this.#stream = stream
    this.#state = "active"
  }

  accept(samples) {
    if (!this.#stream) return false
    if (!(samples instanceof Float32Array)) throw new TypeError("Expected Float32Array samples")
    try {
      this.#stream.accept(samples)
      return true
    } catch (error) {
      this.stop()
      this.#onError(error)
      return false
    }
  }

  #close() {
    const stream = this.#stream
    this.#stream = null
    stream?.close()
  }

  pause() {
    if (!this.#stream) return
    this.#state = "paused"
    this.#close()
  }

  resume() {
    if (this.#state === "paused") this.#open()
  }

  stop() {
    if (this.#state === "disposed") return
    this.#state = "idle"
    this.#loading?.abort()
    this.#loading = null
    this.#close()
  }

  dispose() {
    this.stop()
    this.#state = "disposed"
    this.#model?.dispose()
    this.#model = null
  }
}

// Inject a locally hosted vosk-browser engine. Its Model constructor exposes
// the worker immediately, so abandoning a slow download releases it too.
export function vosk({ engine, modelUrl, timeout = 45000 }) {
  if (typeof engine?.Model !== "function") throw new TypeError("Expected a Vosk engine")
  if (!modelUrl) throw new TypeError("Expected a model URL")
  const url = new URL(modelUrl, location.href)
  if (!["http:", "https:"].includes(url.protocol) || url.origin !== location.origin) {
    throw new Error("Voice models must be served from the current origin")
  }

  return {
    load(signal) {
      return new Promise((resolve, reject) => {
        const model = new engine.Model(url.href, -1)
        let settled = false
        const timer = setTimeout(() => fail(new Error("Voice model timed out")), timeout)
        const cancel = () => fail(signal.reason)
        function settle() {
          settled = true
          clearTimeout(timer)
          signal.removeEventListener("abort", cancel)
        }
        function fail(error) {
          if (settled) return
          settle()
          model.terminate()
          reject(error)
        }
        signal.addEventListener("abort", cancel, { once: true })
        model.on("error", () => fail(new Error("Voice model failed to load")))
        model.on("load", ({ result }) => {
          if (settled) return
          if (!result) return fail(new Error("Voice model failed to load"))
          settle()
          resolve({
            dispose: () => model.terminate(),
            open: ({ sampleRate, result, error }) => {
              const recognizer = new model.KaldiRecognizer(sampleRate)
              recognizer.on("partialresult", (event) => result("partial", event.result.partial))
              recognizer.on("result", (event) => result("final", event.result.text))
              recognizer.on("error", () => error(new Error("Speech recognition failed")))
              return {
                accept: (samples) => recognizer.acceptWaveformFloat(samples, sampleRate),
                close: () => recognizer.remove()
              }
            }
          })
        })
      })
    }
  }
}
