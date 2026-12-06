import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const sourceURL = new URL('../Sources/KeyboardDictationDemoKeyboard/WebAudioCapture.swift', import.meta.url)
const script = readFileSync(sourceURL, 'utf8').match(/<script>([\s\S]*?)<\/script>/)?.[1]
assert.ok(script, 'Missing inline WebKit capture script')

async function record(inputRate, targetRate) {
  let processor
  const frames = []
  const track = { readyState: 'live', stop() {} }
  const stream = { getTracks: () => [track], getAudioTracks: () => [track] }
  const audioNode = () => ({ connect() {}, disconnect() {} })
  class AudioContext {
    sampleRate = inputRate
    state = 'running'
    async resume() {}
    async close() {}
    createGain() { return { ...audioNode(), gain: {} } }
    createMediaStreamSource() { return audioNode() }
    createAnalyser() { return { ...audioNode(), frequencyBinCount: 128, getByteFrequencyData() {} } }
    createScriptProcessor() {
      processor = audioNode()
      return processor
    }
  }
  const capture = {
    postMessage(message) {
      if (message.type === 'failed') throw new Error(message.reason)
      if (message.type === 'audio') frames.push(Buffer.from(message.data, 'base64'))
    }
  }
  const window = { webkit: { messageHandlers: { capture } } }
  runInNewContext(script, {
    window, AudioContext, performance, btoa, setInterval: () => 1, clearInterval() {},
    navigator: { mediaDevices: { getUserMedia: async () => stream } }
  })
  await window.startCapture(targetRate, 'test')
  for (let offset = 0; offset < inputRate; offset += 1024) {
    const input = new Float32Array(Math.min(1024, inputRate - offset))
    for (let i = 0; i < input.length; i++) input[i] = offset + i < inputRate / 2 ? 0.5 : -0.5
    processor.onaudioprocess({ inputBuffer: { getChannelData: () => input } })
  }
  window.stopCapture()
  return Buffer.concat(frames)
}

for (const inputRate of [8000, 16000, 24000, 44100, 48000, 96000]) {
  for (const targetRate of [16000, 24000]) {
    const pcm = await record(inputRate, targetRate)
    const description = `${inputRate} Hz to ${targetRate} Hz`
    assert.equal(pcm.length % 2, 0, description)
    assert.ok(Math.abs(pcm.length / 2 - targetRate) <= 1, description)
    for (let i = 0; i < pcm.length / 2; i++) {
      if (Math.abs(i - targetRate / 2) > 1) {
        assert.equal(pcm.readInt16LE(2 * i), i < targetRate / 2 ? 16383 : -16383, description)
      }
    }
  }
}
console.log('Passed PCM duration and sample-value checks for all 12 rate combinations.')
