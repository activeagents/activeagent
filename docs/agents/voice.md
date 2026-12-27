---
title: Voice Input
description: Receive live hypotheses and final utterances from a speech recognizer.
---
# Voice input

A speech recognizer can revise the same words several times. Use the latest
partial result for live captions and a final result for an interaction. This
is separate from the [streaming output callbacks](/agents/streaming), where
each text delta appends to a response.

## Configure the recognizer

```ruby
class CaptionAgent < ActiveAgent::Base
  voice_with :local, model: "/models/speech.tar.gz", sample_rate: 16_000
end
```

`CaptionAgent.voice_options` returns a frozen hash with `provider`, `model`
and `sample_rate`. The rate defaults to 16,000 Hz. Subclasses inherit those
settings until they call `voice_with`. Use public identifiers here. A Rails
view can pass the options to a local recognizer through a data attribute.
Prompt credentials and provider settings stay separate.

```erb
<%= tag.div data: { controller: "captions", captions_options_value: CaptionAgent.voice_options } %>
```

The app chooses the runtime. Reading these options starts no background
work, opens no microphone and makes no network request. To keep speech
entirely on the device, consume recognition results in the browser too.
See [Browser Voice Recognition](/agents/browser_voice) for a local Vosk adapter.

## Accept results from an existing recognizer

For a recognizer already returning results, create a session for each stream.
Here is a serial consumer for a Ruby callback or decoded JSON messages.

```ruby
session = CaptionAgent.voice_session do |event|
  if event.final?
    captions.commit(event.text) unless event.text.empty?
    captions.preview("")
  else
    captions.preview(event.text)
  end
end

session.receive(type: "partial", text: "next", sequence: 1)
session.receive(JSON.parse('{"type":"partial","text":"next step","sequence":2}'))
session.receive(type: "final", text: "next stop", sequence: 3)
session.finish
```

Each event has a positive integer `sequence`, a `type` of `"partial"` or
`"final"`, and UTF-8 `text`. An empty partial clears a preview. A final clears
`session.partial` and leaves the stream open for another utterance.
The consumer decides whether a final should become agent input. ActiveAgent
retains only the current hypothesis and last sequence number while open.

A session expects one ordered producer. Deliver messages serially.
`receive` returns the immutable event, or `nil` for an older, repeated or
late sequence. Malformed messages raise `ArgumentError`. Both `finish` and
`cancel` discard unconfirmed text and release the consumer. The first
terminal state wins. Use a fresh session and sequence on reconnect.

If you deliberately forward transcripts to Rails, authenticate the stream
and bound message size in the transport. Handle the text as untrusted user
input and avoid logging it. A sequence number only prevents replays within
one session.

## Feed audio chunks to a Ruby recognizer

`stream_voice` accepts an enumerable and a recognizer factory. The factory
receives the three voice options as keywords and opens a decoder for this
stream. Connect the decoder to the speech SDK in your app.

```ruby
factory = ->(**options) { MySpeechDecoder.new(**options) }

CaptionAgent.stream_voice(audio_chunks, recognizer: factory) do |event|
  next unless event.final? && event.text.present?

  ReplyAgent.answer(message: event.text).prompt_later
end
```

The decoder implements three methods.

- `accept(chunk)` consumes one chunk and synchronously yields zero or more
  pairs such as `yield "partial", "next"`. The source and decoder agree on
  sample format and channel count.
- `finish` flushes pending results after the last chunk, using the same yield
  convention. A failed read, decoder or consumer skips any remaining input.
- `close` releases resources even after an exception or an early exit.

ActiveAgent assigns sequence numbers in yield order and returns the finished
session. Audio flows one chunk at a time. A speech SDK is only required by
the app supplying the decoder.
