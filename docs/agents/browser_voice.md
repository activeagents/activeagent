---
title: Browser Voice Recognition
description: Feed local audio to a speech model and receive voice events in a Rails application.
---
# Browser voice recognition

Use the browser module with [voice input](/agents/voice) to caption an
audio stream on the device. The application supplies a microphone or other
audio source and chooses what to do with each recognition event. The module
opens no microphone, sends no audio or transcript to Rails, and provides no
remote fallback.

## Install the browser module

For a Rails app using Propshaft and importmap-rails, expose the JavaScript
directory from the installed gem.

```ruby
# config/initializers/assets.rb
gem_root = Gem.loaded_specs.fetch("activeagent").full_gem_path
Rails.application.config.assets.paths << File.join(gem_root, "lib/active_agent/browser")

# config/importmap.rb
pin "active_agent/voice", to: "voice.js"
```

The Vosk adapter accepts the browser build of [vosk-browser](https://github.com/ccoreilly/vosk-browser)
and a compatible model archive. The app provides both. For example, serve
the 0.0.8 distribution's `dist/vosk.js` as a local script and load it
before calling `vosk`. Serve a gzip-compressed tar archive containing the
`model/` directory from the same origin. The initial model download can be
large. Check the model license and your app's worker and WebAssembly policy
before deploying. Keep the model path local and free of redirects.

## Connect the recognizer

Set `voice_with :vosk, model: "/models/speech.tar.gz"` on the agent. Pass
its public `voice_options` to the view as shown in [Voice Input](/agents/voice).
The following function connects an existing AudioWorklet message port that
delivers mono `Float32Array` frames at the configured sample rate.

```js
import { VoiceSession, vosk } from "active_agent/voice"

export async function caption(port, options, display, reportError) {
  const session = new VoiceSession({
    adapter: vosk({ engine: window.Vosk, modelUrl: options.model }),
    sampleRate: options.sample_rate,
    onResult: ({ type, text }) => {
      if (type === "final" && text) display.commit(text)
      display.preview(type === "partial" ? text : "")
    },
    onError: reportError
  })

  try {
    await session.start()
    port.onmessage = ({ data }) => session.accept(data)
    return session
  } catch (error) {
    session.dispose()
    throw error
  }
}
```

Provide floating-point samples in the range −1 to 1. The default rate is
16,000 Hz. The host controls resampling. In particular, check the audio
context's actual sample rate before connecting the worklet.

Each callback receives `{ type, text, sequence }` in the same format as
`ActiveAgent::VoiceSession#receive`. A revised partial replaces the displayed
hypothesis. An empty partial clears it. Repeated identical partials are
skipped. Sequence numbers increase from one for the lifetime of the
JavaScript session. Treat the text as untrusted input when displaying it.

## Release resources

- `start()` resolves when the model and recognizer are ready. Load failures
  reject the promise. The Vosk adapter times out after 45 seconds by default.
- `accept(frame)` returns false while inactive. Recognition errors stop
  the stream and reach `onError`.
- `pause()` discards the current hypothesis. `resume()` opens a new recognizer
  using the same model.
- `stop()` abandons any pending results. Call `start()` to use the model
  again. Stopping a pending start rejects it with an abort error.
- `dispose()` also releases the model and permanently closes the session.

On Stimulus disconnect, detach the message handler, dispose of the session,
and release the audio resources owned by the controller. To cancel during
loading, keep a reference to the session before awaiting `start()`.

## Other engines

Supply an adapter with an asynchronous `load(signal)` method. It must
honor cancellation and resolve to an object with `dispose()` and
`open({ sampleRate, result, error })`. Each call to `open` returns a fresh
stream with synchronous `accept(samples)` and `close()` methods. After
opening, report revisions with `result("partial", text)`, confirmed utterances
with `result("final", text)`, and recognition failures with `error(exception)`.
