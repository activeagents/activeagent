import assert from "node:assert/strict"
import test from "node:test"
import { VoiceSession, vosk } from "../../lib/active_agent/browser/voice.js"

globalThis.location = new URL("https://example.test/room")

// A local engine double with the event and lifetime API of vosk-browser.
// No microphone, network access or model download is needed.
function setup({ timeout, modelUrl = "/models/demo.tar.gz", sampleRate = 16000 } = {}) {
  const models = [], streams = [], results = [], errors = []
  class Emitter {
    handlers = {}
    on(event, fn) { this.handlers[event] = fn }
    emit(event, payload) { this.handlers[event](payload) }
  }
  class Model extends Emitter {
    constructor(url) {
      super()
      this.url = url
      models.push(this)
    }
    terminated = 0
    terminate() { this.terminated++ }
    KaldiRecognizer = class extends Emitter {
      constructor(rate) {
        super()
        this.rate = rate
        streams.push(this)
      }
      removed = 0
      remove() { this.removed++ }
      acceptWaveformFloat(...args) { this.received = args }
    }
  }
  const session = new VoiceSession({
    adapter: vosk({ engine: { Model }, modelUrl, timeout }),
    sampleRate,
    onResult: event => results.push(event),
    onError: error => errors.push(error)
  })
  async function start() {
    const ready = session.start()
    models.at(-1).emit("load", { result: true })
    await ready
  }
  return { models, streams, results, errors, session, start }
}

test("feeds frames at the configured rate and emits sequenced revisions and finals", async () => {
  const { session, models, streams, results, start } = setup({ sampleRate: 24000 })
  const frame = Float32Array.of(0.1, -0.1)
  assert.equal(session.accept(frame), false)
  await start()
  assert.equal(models[0].url, "https://example.test/models/demo.tar.gz")
  const [stream] = streams
  assert.equal(stream.rate, 24000)
  assert.throws(() => session.accept(new Uint8Array()), /Float32Array/)
  assert.equal(session.accept(frame), true)
  assert.deepEqual(stream.received, [frame, 24000])
  for (const partial of ["", "a", "a", "", "a test"]) {
    stream.emit("partialresult", { result: { partial } })
  }
  stream.emit("result", { result: { text: "a test" } })
  assert.deepEqual(results, [
    { type: "partial", text: "a", sequence: 1 },
    { type: "partial", text: "", sequence: 2 },
    { type: "partial", text: "a test", sequence: 3 },
    { type: "final", text: "a test", sequence: 4 }
  ])
  session.dispose()
})

test("pause and stop discard late messages while keeping the loaded model", async () => {
  const { session, models, streams, results, errors, start } = setup()
  await start()
  await assert.rejects(session.start(), /active/)
  session.pause()
  session.pause()
  assert.equal(session.accept(new Float32Array(16)), false)
  session.resume()
  streams[0].emit("result", { result: { text: "late" } })
  streams[0].emit("error", {})
  streams[1].emit("result", { result: { text: "current" } })
  session.stop()
  await session.start()
  streams[2].emit("result", { result: { text: "next" } })
  session.dispose()
  session.dispose()
  streams[2].emit("result", { result: { text: "late" } })
  await assert.rejects(session.start(), /disposed/)
  assert.deepEqual(results.map(event => event.text), ["current", "next"])
  assert.equal(errors.length, 0)
  assert.equal(models.length, 1)
  assert.equal(models[0].terminated, 1)
  assert.deepEqual(streams.map(stream => stream.removed), [1, 1, 1])
})

test("aborting a load does not cancel its replacement", async () => {
  const { session, models, streams, start } = setup()
  const first = session.start()
  session.stop()
  await Promise.all([assert.rejects(first, { name: "AbortError" }), start()])
  models[0].emit("load", { result: true })
  assert.equal(models[0].terminated, 1)
  assert.equal(session.state, "active")
  assert.equal(streams.length, 1)
  session.dispose()
})

test("dispose during startup frees a model that is already resolving", async () => {
  const { session, models, streams, start } = setup()
  const begun = start()
  session.dispose()
  await assert.rejects(begun, { name: "AbortError" })
  assert.equal(session.state, "disposed")
  assert.equal(models[0].terminated, 1)
  assert.equal(streams.length, 0)
})

test("a failed or stalled model is released and can be retried", async () => {
  const { session, models, start } = setup({ timeout: 5 })
  const failed = session.start()
  models[0].emit("load", { result: false })
  await assert.rejects(failed, /failed to load/)
  await assert.rejects(session.start(), /timed out/)
  await start()
  session.dispose()
  assert.deepEqual(models.map(model => model.terminated), [1, 1, 1])
})

test("recognizer errors close the stream and reach the error callback once", async () => {
  const { session, streams, errors, start } = setup()
  await start()
  streams[0].emit("error", {})
  streams[0].emit("error", {})
  assert.equal(errors.length, 1)
  assert.equal(session.state, "idle")
  await session.start()
  streams[1].acceptWaveformFloat = () => { throw new Error("stopped") }
  assert.equal(session.accept(Float32Array.of(0)), false)
  assert.equal(errors[1].message, "stopped")
  session.dispose()
})

test("rejects remote model URLs and invalid rates before touching the engine", () => {
  for (const modelUrl of ["https://other.test/model", "//other.test/model", "data:text/plain,test"]) {
    assert.throws(() => setup({ modelUrl }), /current origin/)
  }
  assert.throws(() => setup({ sampleRate: -1 }), /sample rate/)
})
