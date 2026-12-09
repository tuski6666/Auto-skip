/**
 * inflate.js - Bounded-memory streaming RFC 1951 (raw DEFLATE) decompressor.
 * Uses a fixed 32 KB sliding window and emits fixed-size chunks (default 64 KB)
 * via onChunk(Uint8Array), guaranteeing O(1) memory even on 500 MB+ Mach-O entries.
 */
(function (root) {
  'use strict';

  const LENGTH_BASE = new Uint16Array([
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
  ]);
  const LENGTH_EXTRA = new Uint8Array([
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
  ]);
  const DIST_BASE = new Uint16Array([
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
  ]);
  const DIST_EXTRA = new Uint8Array([
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
  ]);
  const CL_ORDER = new Uint8Array([
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
  ]);

  function buildHuffmanTable(lengths, numSyms) {
    const counts = new Uint16Array(16);
    let maxBits = 0;
    for (let i = 0; i < numSyms; i++) {
      const len = lengths[i];
      if (len > 0) {
        counts[len]++;
        if (len > maxBits) maxBits = len;
      }
    }
    if (maxBits === 0) {
      return { maxBits: 1, counts, symbols: new Uint16Array(0), offsets: new Int32Array(16) };
    }
    const offsets = new Int32Array(16);
    let left = 1;
    for (let bits = 1; bits <= 15; bits++) {
      left <<= 1;
      left -= counts[bits];
      if (left < 0) {
        throw new Error('Invalid Huffman tree (oversubscribed)');
      }
    }
    const nextCode = new Uint16Array(16);
    let total = 0;
    for (let bits = 1; bits <= maxBits; bits++) {
      offsets[bits] = total;
      nextCode[bits] = total;
      total += counts[bits];
    }
    const symbols = new Uint16Array(total);
    for (let sym = 0; sym < numSyms; sym++) {
      const len = lengths[sym];
      if (len !== 0) {
        symbols[nextCode[len]++] = sym;
      }
    }
    return { maxBits, counts, symbols, offsets };
  }

  const FIXED_LIT_TABLE = (function () {
    const lens = new Uint8Array(288);
    for (let i = 0; i <= 143; i++) lens[i] = 8;
    for (let i = 144; i <= 255; i++) lens[i] = 9;
    for (let i = 256; i <= 279; i++) lens[i] = 7;
    for (let i = 280; i <= 287; i++) lens[i] = 8;
    return buildHuffmanTable(lens, 288);
  })();

  const FIXED_DIST_TABLE = (function () {
    const lens = new Uint8Array(32);
    lens.fill(5);
    return buildHuffmanTable(lens, 32);
  })();

  /**
   * Synchronous/chunked state-machine raw DEFLATE inflater.
   * Feed compressed Uint8Array slices via push(chunk); emits uncompressed slices via onOutput(Uint8Array).
   */
  class RawDeflateStream {
    constructor(onOutput, outputChunkSize = 65536) {
      this.onOutput = onOutput;
      this.window = new Uint8Array(32768);
      this.winPos = 0;
      this.outBuf = new Uint8Array(outputChunkSize);
      this.outPos = 0;
      this.totalOut = 0;

      this.bitBuf = 0;
      this.bitCount = 0;
      this.inChunk = null;
      this.inPos = 0;

      // State machine
      this.state = 'BLOCK_HEADER';
      this.bfinal = 0;
      this.done = false;
      this.aborted = false;

      // Stored block state
      this.storedLen = 0;
      this.storedHeaderBytes = new Uint8Array(4);
      this.storedHeaderPos = 0;

      // Dynamic header state
      this.hlit = 0;
      this.hdist = 0;
      this.hclen = 0;
      this.clLengths = new Uint8Array(19);
      this.clIdx = 0;
      this.clTable = null;
      this.codeLengths = new Uint8Array(320);
      this.codeIdx = 0;
      this.pendingRepeatSym = -1;

      // Symbol decoding state
      this.litTable = null;
      this.distTable = null;
      this.symState = 'LIT'; // LIT | LEN_EXTRA | DIST | DIST_EXTRA | COPY
      this.curLen = 0;
      this.curExtraBits = 0;
      this.curDist = 0;
      this.huffCode = 0;
      this.huffFirst = 0;
      this.huffIndex = 0;
      this.huffLen = 0;
    }

    abort() {
      this.aborted = true;
    }

    _flushOutput() {
      if (this.outPos > 0 && !this.aborted) {
        this.onOutput(this.outBuf.subarray(0, this.outPos));
        this.outPos = 0;
      }
    }

    _emitByte(b) {
      this.window[this.winPos] = b;
      this.winPos = (this.winPos + 1) & 32767;
      this.outBuf[this.outPos++] = b;
      this.totalOut++;
      if (this.outPos === this.outBuf.length) {
        this._flushOutput();
      }
    }

    _needBits(n) {
      while (this.bitCount < n) {
        if (this.inPos >= this.inChunk.length) {
          return false;
        }
        this.bitBuf = (this.bitBuf | (this.inChunk[this.inPos++] << this.bitCount)) >>> 0;
        this.bitCount += 8;
      }
      return true;
    }

    _takeBits(n) {
      const val = this.bitBuf & ((1 << n) - 1);
      this.bitBuf >>>= n;
      this.bitCount -= n;
      return val;
    }

    _decodeSymbolStep(table) {
      while (this.huffLen < 15) {
        if (this.bitCount === 0) {
          if (this.inPos >= this.inChunk.length) return -1;
          this.bitBuf = this.inChunk[this.inPos++];
          this.bitCount = 8;
        }
        this.huffCode |= (this.bitBuf & 1);
        this.bitBuf >>>= 1;
        this.bitCount--;
        this.huffLen++;

        const count = table.counts[this.huffLen];
        if (this.huffCode - count < this.huffFirst) {
          const sym = table.symbols[this.huffIndex + (this.huffCode - this.huffFirst)];
          this.huffCode = 0;
          this.huffFirst = 0;
          this.huffIndex = 0;
          this.huffLen = 0;
          return sym;
        }
        this.huffIndex += count;
        this.huffFirst += count;
        this.huffFirst <<= 1;
        this.huffCode <<= 1;
      }
      throw new Error('Corrupt DEFLATE Huffman stream');
    }

    push(chunk) {
      if (this.done || this.aborted || !chunk || chunk.length === 0) {
        return;
      }
      this.inChunk = chunk;
      this.inPos = 0;

      while (!this.done && !this.aborted) {
        if (this.state === 'BLOCK_HEADER') {
          if (!this._needBits(3)) break;
          this.bfinal = this._takeBits(1);
          const btype = this._takeBits(2);
          if (btype === 0) {
            this.bitBuf = 0;
            this.bitCount = 0;
            this.storedHeaderPos = 0;
            this.state = 'STORED_HEADER';
          } else if (btype === 1) {
            this.litTable = FIXED_LIT_TABLE;
            this.distTable = FIXED_DIST_TABLE;
            this.symState = 'LIT';
            this.state = 'DECODE_SYMBOLS';
          } else if (btype === 2) {
            this.state = 'DYN_COUNTS';
          } else {
            throw new Error('Invalid DEFLATE block type 3');
          }
        } else if (this.state === 'STORED_HEADER') {
          while (this.storedHeaderPos < 4 && this.inPos < this.inChunk.length) {
            this.storedHeaderBytes[this.storedHeaderPos++] = this.inChunk[this.inPos++];
          }
          if (this.storedHeaderPos < 4) break;
          const len = this.storedHeaderBytes[0] | (this.storedHeaderBytes[1] << 8);
          const nlen = this.storedHeaderBytes[2] | (this.storedHeaderBytes[3] << 8);
          if ((len ^ 0xffff) !== nlen) {
            throw new Error('Invalid DEFLATE stored block length');
          }
          this.storedLen = len;
          if (this.storedLen === 0) {
            if (this.bfinal) {
              this.done = true;
            } else {
              this.state = 'BLOCK_HEADER';
            }
          } else {
            this.state = 'STORED_DATA';
          }
        } else if (this.state === 'STORED_DATA') {
          const avail = this.inChunk.length - this.inPos;
          if (avail === 0) break;
          const take = Math.min(avail, this.storedLen);
          for (let i = 0; i < take; i++) {
            this._emitByte(this.inChunk[this.inPos++]);
            if (this.aborted) break;
          }
          this.storedLen -= take;
          if (this.storedLen === 0) {
            if (this.bfinal) {
              this.done = true;
            } else {
              this.state = 'BLOCK_HEADER';
            }
          }
        } else if (this.state === 'DYN_COUNTS') {
          if (!this._needBits(14)) break;
          this.hlit = this._takeBits(5) + 257;
          this.hdist = this._takeBits(5) + 1;
          this.hclen = this._takeBits(4) + 4;
          if (this.hlit > 286 || this.hdist > 30) {
            throw new Error('Invalid DEFLATE dynamic tree counts');
          }
          this.clLengths.fill(0);
          this.clIdx = 0;
          this.state = 'DYN_CL';
        } else if (this.state === 'DYN_CL') {
          while (this.clIdx < this.hclen) {
            if (!this._needBits(3)) break;
            this.clLengths[CL_ORDER[this.clIdx++]] = this._takeBits(3);
          }
          if (this.clIdx < this.hclen) break;
          this.clTable = buildHuffmanTable(this.clLengths, 19);
          this.codeLengths.fill(0);
          this.codeIdx = 0;
          this.pendingRepeatSym = -1;
          this.state = 'DYN_CODES';
        } else if (this.state === 'DYN_CODES') {
          const totalCodes = this.hlit + this.hdist;
          let needMore = false;
          while (this.codeIdx < totalCodes) {
            if (this.pendingRepeatSym === -1) {
              const sym = this._decodeSymbolStep(this.clTable);
              if (sym === -1) {
                needMore = true;
                break;
              }
              if (sym < 16) {
                this.codeLengths[this.codeIdx++] = sym;
              } else {
                this.pendingRepeatSym = sym;
              }
            } else {
              const sym = this.pendingRepeatSym;
              let extraBits = 0;
              let base = 0;
              let val = 0;
              if (sym === 16) {
                if (this.codeIdx === 0) throw new Error('Invalid DEFLATE code length repeat');
                extraBits = 2;
                base = 3;
                val = this.codeLengths[this.codeIdx - 1];
              } else if (sym === 17) {
                extraBits = 3;
                base = 3;
                val = 0;
              } else {
                extraBits = 7;
                base = 11;
                val = 0;
              }
              if (!this._needBits(extraBits)) {
                needMore = true;
                break;
              }
              const rep = base + this._takeBits(extraBits);
              if (this.codeIdx + rep > totalCodes) {
                throw new Error('DEFLATE code length repeat overflow');
              }
              for (let r = 0; r < rep; r++) {
                this.codeLengths[this.codeIdx++] = val;
              }
              this.pendingRepeatSym = -1;
            }
          }
          if (needMore) break;
          if (this.codeLengths[256] === 0) {
            throw new Error('Missing end-of-block symbol in DEFLATE stream');
          }
          this.litTable = buildHuffmanTable(this.codeLengths.subarray(0, this.hlit), this.hlit);
          this.distTable = buildHuffmanTable(this.codeLengths.subarray(this.hlit, totalCodes), this.hdist);
          this.symState = 'LIT';
          this.state = 'DECODE_SYMBOLS';
        } else if (this.state === 'DECODE_SYMBOLS') {
          let needMore = false;
          while (!this.aborted) {
            if (this.symState === 'LIT') {
              const sym = this._decodeSymbolStep(this.litTable);
              if (sym === -1) {
                needMore = true;
                break;
              }
              if (sym < 256) {
                this._emitByte(sym);
              } else if (sym === 256) {
                if (this.bfinal) {
                  this.done = true;
                } else {
                  this.state = 'BLOCK_HEADER';
                }
                break;
              } else {
                const idx = sym - 257;
                if (idx >= LENGTH_BASE.length) {
                  throw new Error('Invalid DEFLATE length symbol');
                }
                this.curLen = LENGTH_BASE[idx];
                this.curExtraBits = LENGTH_EXTRA[idx];
                this.symState = this.curExtraBits > 0 ? 'LEN_EXTRA' : 'DIST';
              }
            } else if (this.symState === 'LEN_EXTRA') {
              if (!this._needBits(this.curExtraBits)) {
                needMore = true;
                break;
              }
              this.curLen += this._takeBits(this.curExtraBits);
              this.symState = 'DIST';
            } else if (this.symState === 'DIST') {
              const dsym = this._decodeSymbolStep(this.distTable);
              if (dsym === -1) {
                needMore = true;
                break;
              }
              if (dsym >= DIST_BASE.length) {
                throw new Error('Invalid DEFLATE distance symbol');
              }
              this.curDist = DIST_BASE[dsym];
              this.curExtraBits = DIST_EXTRA[dsym];
              this.symState = this.curExtraBits > 0 ? 'DIST_EXTRA' : 'COPY';
            } else if (this.symState === 'DIST_EXTRA') {
              if (!this._needBits(this.curExtraBits)) {
                needMore = true;
                break;
              }
              this.curDist += this._takeBits(this.curExtraBits);
              this.symState = 'COPY';
            } else if (this.symState === 'COPY') {
              let dist = this.curDist;
              let len = this.curLen;
              if (dist <= 0 || dist > 32768 || dist > this.totalOut) {
                throw new Error('Invalid DEFLATE back-reference distance');
              }
              for (let i = 0; i < len; i++) {
                const b = this.window[(this.winPos - dist) & 32767];
                this._emitByte(b);
                if (this.aborted) break;
              }
              this.symState = 'LIT';
            }
          }
          if (needMore) break;
        }
      }

      if (this.done) {
        this._flushOutput();
      }
    }

    finish() {
      this._flushOutput();
      if (!this.done && !this.aborted) {
        throw new Error('Truncated DEFLATE stream');
      }
    }
  }

  root.AutoSkipInflate = { RawDeflateStream };
})(typeof window !== 'undefined' ? window : globalThis);
