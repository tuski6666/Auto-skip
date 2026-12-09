/**
 * bplist.js - Zero-dependency Apple Info.plist parser (Binary bplist00 + XML plist).
 * Extracts metadata cleanly in browser without external libraries.
 */
(function (root) {
  'use strict';

  function parseXmlPlist(text) {
    const parser = new DOMParser();
    const doc = parser.parseFromString(text, 'application/xml');
    if (doc.querySelector('parsererror')) {
      throw new Error('Invalid XML Info.plist');
    }
    const plistEl = doc.documentElement;
    if (!plistEl) throw new Error('Empty XML Info.plist');

    function firstElementChild(node) {
      for (let c = node.firstChild; c; c = c.nextSibling) {
        if (c.nodeType === 1) return c;
      }
      return null;
    }

    function parseNode(node) {
      const tag = node.tagName;
      if (tag === 'dict') {
        const obj = {};
        let currentKey = null;
        for (let c = node.firstChild; c; c = c.nextSibling) {
          if (c.nodeType !== 1) continue;
          if (c.tagName === 'key') {
            currentKey = c.textContent || '';
          } else if (currentKey !== null) {
            obj[currentKey] = parseNode(c);
            currentKey = null;
          }
        }
        return obj;
      }
      if (tag === 'array') {
        const arr = [];
        for (let c = node.firstChild; c; c = c.nextSibling) {
          if (c.nodeType === 1) arr.push(parseNode(c));
        }
        return arr;
      }
      if (tag === 'string' || tag === 'data' || tag === 'date') {
        return node.textContent || '';
      }
      if (tag === 'integer') {
        return parseInt(node.textContent || '0', 10);
      }
      if (tag === 'real') {
        return parseFloat(node.textContent || '0');
      }
      if (tag === 'true') return true;
      if (tag === 'false') return false;
      return node.textContent || null;
    }

    const rootNode = firstElementChild(plistEl);
    return rootNode ? parseNode(rootNode) : {};
  }

  function readUIntBE(bytes, offset, length) {
    let val = 0;
    for (let i = 0; i < length; i++) {
      val = val * 256 + bytes[offset + i];
    }
    return val;
  }

  function readBigInt64BE(view, offset) {
    const hi = view.getInt32(offset, false);
    const lo = view.getUint32(offset + 4, false);
    return (BigInt(hi) << 32n) | BigInt(lo);
  }

  function parseBinaryPlist(bytes) {
    if (bytes.length < 40) {
      throw new Error('Truncated binary plist');
    }
    const header = String.fromCharCode(
      bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7]
    );
    if (!header.startsWith('bplist0')) {
      throw new Error('Not a valid bplist0x header');
    }

    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const trailerOffset = bytes.length - 32;
    const offsetIntSize = bytes[trailerOffset + 6];
    const objectRefSize = bytes[trailerOffset + 7];
    const numObjects = Number(readBigInt64BE(view, trailerOffset + 8));
    const topObject = Number(readBigInt64BE(view, trailerOffset + 16));
    const offsetTableOffset = Number(readBigInt64BE(view, trailerOffset + 24));

    if (
      offsetIntSize < 1 || offsetIntSize > 8 ||
      objectRefSize < 1 || objectRefSize > 8 ||
      numObjects <= 0 || numObjects > 1000000 ||
      offsetTableOffset + numObjects * offsetIntSize > trailerOffset
    ) {
      throw new Error('Invalid binary plist trailer');
    }

    const offsets = new Array(numObjects);
    for (let i = 0; i < numObjects; i++) {
      offsets[i] = readUIntBE(bytes, offsetTableOffset + i * offsetIntSize, offsetIntSize);
    }

    const utf8Decoder = new TextDecoder('utf-8');
    const visiting = new Set();
    const MAX_GRAPH_EXPANSIONS = 50000;
    const MAX_CONTAINER_ITEMS = 65536;
    let graphExpansions = 0;

    function readLength(objInfo, cursor) {
      if (objInfo !== 0x0f) {
        return { length: objInfo, nextOffset: cursor };
      }
      if (cursor >= offsetTableOffset) {
        throw new Error('bplist extended length out of bounds');
      }
      const intMarker = bytes[cursor];
      if ((intMarker & 0xf0) !== 0x10) {
        throw new Error('Invalid bplist extended length marker');
      }
      const byteCount = 1 << (intMarker & 0x0f);
      if (byteCount > 8 || cursor + 1 + byteCount > offsetTableOffset) {
        throw new Error('bplist extended length byteCount out of bounds');
      }
      const length = readUIntBE(bytes, cursor + 1, byteCount);
      return { length, nextOffset: cursor + 1 + byteCount };
    }

    function parseObject(objIndex, depth) {
      if (depth > 128) {
        throw new Error('bplist nesting depth exceeded');
      }
      if (++graphExpansions > MAX_GRAPH_EXPANSIONS) {
        throw new Error('bplist graph expansion limit exceeded');
      }
      if (objIndex < 0 || objIndex >= numObjects) {
        throw new Error('bplist object ref out of bounds');
      }
      if (visiting.has(objIndex)) {
        return null;
      }
      visiting.add(objIndex);
      try {
        const offset = offsets[objIndex];
        if (offset < 8 || offset >= offsetTableOffset) {
          throw new Error('bplist object offset out of bounds');
        }
        const marker = bytes[offset];
        const objType = (marker & 0xf0) >> 4;
        const objInfo = marker & 0x0f;

        if (objType === 0x0) {
          if (objInfo === 0x0) return null;
          if (objInfo === 0x8) return false;
          if (objInfo === 0x9) return true;
          return null;
        }
        if (objType === 0x1) {
          const byteCount = 1 << objInfo;
          if (byteCount > 16 || offset + 1 + byteCount > offsetTableOffset) {
            throw new Error('bplist integer out of bounds');
          }
          if (byteCount <= 4) {
            return readUIntBE(bytes, offset + 1, byteCount);
          }
          if (byteCount === 8) {
            const bi = readBigInt64BE(view, offset + 1);
            return bi <= BigInt(Number.MAX_SAFE_INTEGER) && bi >= BigInt(Number.MIN_SAFE_INTEGER)
              ? Number(bi)
              : bi.toString();
          }
          return readUIntBE(bytes, offset + 1, Math.min(byteCount, 6));
        }
        if (objType === 0x2) {
          const byteCount = 1 << objInfo;
          if (offset + 1 + byteCount > offsetTableOffset) {
            throw new Error('bplist real out of bounds');
          }
          if (byteCount === 4) return view.getFloat32(offset + 1, false);
          if (byteCount === 8) return view.getFloat64(offset + 1, false);
          return 0;
        }
        if (objType === 0x3) {
          if (offset + 9 > offsetTableOffset) {
            throw new Error('bplist date out of bounds');
          }
          const sec = view.getFloat64(offset + 1, false);
          return new Date((sec + 978307200) * 1000).toISOString();
        }
        if (objType === 0x4) {
          const info = readLength(objInfo, offset + 1);
          if (info.nextOffset + info.length > offsetTableOffset) {
            throw new Error('bplist data out of bounds');
          }
          return bytes.slice(info.nextOffset, info.nextOffset + info.length);
        }
        if (objType === 0x5) {
          const info = readLength(objInfo, offset + 1);
          if (info.nextOffset + info.length > offsetTableOffset) {
            throw new Error('bplist ascii string out of bounds');
          }
          return utf8Decoder.decode(bytes.subarray(info.nextOffset, info.nextOffset + info.length));
        }
        if (objType === 0x6) {
          const info = readLength(objInfo, offset + 1);
          if (info.nextOffset + info.length * 2 > offsetTableOffset) {
            throw new Error('bplist utf16 string out of bounds');
          }
          let out = '';
          const start = info.nextOffset;
          for (let i = 0; i < info.length; i++) {
            const codeUnit = (bytes[start + i * 2] << 8) | bytes[start + i * 2 + 1];
            out += String.fromCharCode(codeUnit);
          }
          return out;
        }
        if (objType === 0x8) {
          const byteCount = objInfo + 1;
          if (offset + 1 + byteCount > offsetTableOffset) {
            throw new Error('bplist UID out of bounds');
          }
          return { UID: readUIntBE(bytes, offset + 1, byteCount) };
        }
        if (objType === 0xa) {
          const info = readLength(objInfo, offset + 1);
          if (info.length > MAX_CONTAINER_ITEMS || info.nextOffset + info.length * objectRefSize > offsetTableOffset) {
            throw new Error('bplist array out of bounds');
          }
          const arr = [];
          for (let i = 0; i < info.length; i++) {
            const ref = readUIntBE(bytes, info.nextOffset + i * objectRefSize, objectRefSize);
            arr.push(parseObject(ref, depth + 1));
          }
          return arr;
        }
        if (objType === 0xd) {
          const info = readLength(objInfo, offset + 1);
          if (info.length > MAX_CONTAINER_ITEMS || info.nextOffset + info.length * 2 * objectRefSize > offsetTableOffset) {
            throw new Error('bplist dict out of bounds');
          }
          const dict = {};
          const keysStart = info.nextOffset;
          const valsStart = keysStart + info.length * objectRefSize;
          for (let i = 0; i < info.length; i++) {
            const kRef = readUIntBE(bytes, keysStart + i * objectRefSize, objectRefSize);
            const vRef = readUIntBE(bytes, valsStart + i * objectRefSize, objectRefSize);
            const k = parseObject(kRef, depth + 1);
            const v = parseObject(vRef, depth + 1);
            if (typeof k === 'string') {
              dict[k] = v;
            }
          }
          return dict;
        }
        return null;
      } finally {
        visiting.delete(objIndex);
      }
    }

    return parseObject(topObject, 0);
  }

  function parsePlistBytes(bytes) {
    if (!(bytes instanceof Uint8Array)) {
      bytes = new Uint8Array(bytes);
    }
    if (bytes.length >= 6 &&
        bytes[0] === 0x62 && bytes[1] === 0x70 && bytes[2] === 0x6c &&
        bytes[3] === 0x69 && bytes[4] === 0x73 && bytes[5] === 0x74) {
      return parseBinaryPlist(bytes);
    }
    const text = new TextDecoder('utf-8').decode(bytes);
    if (text.trimStart().startsWith('<')) {
      return parseXmlPlist(text);
    }
    throw new Error('Unrecognized Info.plist format');
  }

  root.AutoSkipPlist = { parsePlistBytes, parseBinaryPlist, parseXmlPlist };
})(typeof window !== 'undefined' ? window : globalThis);
