class PcmRingProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    // 0.5s ring buffer at 48kHz stereo
    this.capacity = 24000;
    this.left = new Float32Array(this.capacity);
    this.right = new Float32Array(this.capacity);
    this.writeIdx = 0;
    this.readIdx = 0;
    this.available = 0;
    this.targetFrames = 1920; // 40ms default @ 48kHz
    this.maxFrames = 3840;    // 80ms ceiling before trimming
    this.priming = true;
    this.gain = 1.0;
    this.frameCounter = 0;

    this.port.onmessage = (e) => {
      const msg = e.data;
      if (msg.type === 'pcm') {
        this.pushInt16(new Int16Array(msg.buffer));
      } else if (msg.type === 'config') {
        if (typeof msg.targetMs === 'number') {
          this.targetFrames = Math.max(480, Math.round((msg.targetMs / 1000) * 48000));
          this.maxFrames = this.targetFrames + 1920;
        }
        if (typeof msg.gain === 'number') {
          this.gain = msg.gain;
        }
      }
    };
  }

  pushInt16(int16) {
    const frames = int16.length >> 1;
    for (let i = 0; i < frames; i++) {
      if (this.available >= this.capacity) {
        this.readIdx = (this.readIdx + 1) % this.capacity;
        this.available--;
      }
      this.left[this.writeIdx] = int16[i * 2] / 32768.0;
      this.right[this.writeIdx] = int16[i * 2 + 1] / 32768.0;
      this.writeIdx = (this.writeIdx + 1) % this.capacity;
      this.available++;
    }

    // Drift control: if buffer grows too large, jump ahead to target latency
    if (this.available > this.maxFrames) {
      const drop = this.available - this.targetFrames;
      this.readIdx = (this.readIdx + drop) % this.capacity;
      this.available -= drop;
    }
  }

  process(inputs, outputs) {
    const out = outputs[0];
    const outL = out[0];
    const outR = out[1] || out[0];
    const len = outL.length;

    if (this.priming) {
      if (this.available < this.targetFrames) {
        outL.fill(0);
        if (outR !== outL) outR.fill(0);
        return true;
      }
      this.priming = false;
    }

    const g = this.gain;
    for (let i = 0; i < len; i++) {
      if (this.available > 0) {
        outL[i] = this.left[this.readIdx] * g;
        outR[i] = this.right[this.readIdx] * g;
        this.readIdx = (this.readIdx + 1) % this.capacity;
        this.available--;
      } else {
        outL[i] = 0;
        outR[i] = 0;
        this.priming = true;
      }
    }

    this.frameCounter++;
    if (this.frameCounter >= 25) {
      this.frameCounter = 0;
      this.port.postMessage({
        type: 'stats',
        bufferMs: Math.round((this.available / 48000) * 1000)
      });
    }

    return true;
  }
}

registerProcessor('pcm-ring-processor', PcmRingProcessor);
