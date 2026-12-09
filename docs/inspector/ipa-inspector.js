/**
 * ipa-inspector.js - Zero-OOM streaming IPA + Mach-O + Ad SDK inspector for browsers.
 * Keeps SDK signatures in sync with tools/scan_ipa_sdks.py.
 */
(function (root) {
  'use strict';

  const SUPPORTED_L2_SDKS = {
    'CSJ / Pangle (穿山甲)': ['BUSplashAd', 'CSJSplashAd', 'BUSplashAdView', 'BUAdSDK', 'CSJAdSDK'],
    'Baidu MobAd (百青藤)': ['BaiduMobAdSplash', 'BaiduMobAdSDK'],
    'Meishu (美数)': ['MSSplashAd', 'MSSplashScreenView', 'MSAdSDK'],
    'GDT / Tencent (优量汇)': ['GDTSplashAd', 'GDTSDKConfig'],
    'Kuaishou (快手)': ['KSSplashAdView', 'KSAdSplashManager', 'KSAdSDK'],
  };

  const UNCOVERED_AD_SDKS = {
    'GroMore / CSJMediation': ['BUMSplashAd', 'ABUAdSDK', 'ABMSplashAd', 'CSJMediation', 'GMSplashAd'],
    'Pangle Global (海外穿山甲)': ['PAGLAppOpenAd', 'PAGAppOpenAd', 'PAGSdk'],
    'TopOn / AnyThink': ['ATAdManager', 'ATSplash', 'ATSplashManager', 'AnyThinkSplash', 'AnyThinkSDK'],
    'Sigmob / Wind / WindMill': ['WindSplashAd', 'WindMillSplashAd', 'WindAds', 'Sigmob'],
    'Google AdMob / GAM': ['GADAppOpenAd', 'GAMAppOpenAd', 'GADMobileAds', 'GoogleMobileAds'],
    'Mintegral': ['MTGSplashAD', 'MTGSDK', 'MTGAdSDK'],
    'JD Ad / JADYun (京东联盟)': ['JADSplash', 'JADSplashView', 'JADYunSDK', 'JADAdSDK'],
    'Alimama / Tanx (阿里妈妈)': ['TanxSplash', 'TXAdSplash', 'AlimamaAd', 'TanxSDK'],
    'BeiZi / AdScope (倍孜)': ['BeiZiSplash', 'BeiZiSDK', 'AdScopeSplash'],
    'AppLovin MAX': ['MAAppOpenAd', 'ALSdk', 'AppLovinSDK'],
    'QuMeng / Octopus (趣盟/章鱼)': ['QMSplashAd', 'OctopusSplash', 'OctopusAdSDK'],
    'InMobi / Unity / IronSource': ['IMInterstitial', 'InMobiSDK', 'UnityAds', 'IronSource', 'LPMAppOpenAd'],
  };

  const KNOWN_L2_CLASS_SET = new Set([
    'BUSplashAd',
    'CSJSplashAd',
    'BUSplashAdView',
    'BaiduMobAdSplash',
    'MSSplashAd',
    'MSSplashScreenView',
    'GDTSplashAd',
    'KSSplashAdView',
    'KSAdSplashManager',
  ]);

  const NOISE_SUBSTRINGS = [
    'splash_screen',
    'splashview_bg',
    'splash_image',
    'splash_logo',
    'splash_icon',
    'uiapplication',
    'uilaunch',
  ];

  const ALL_MARKERS = Array.from(
    new Set([
      ...Object.values(SUPPORTED_L2_SDKS).flat(),
      ...Object.values(UNCOVERED_AD_SDKS).flat(),
    ])
  ).sort((a, b) => b.length - a.length);

  function escapeRegex(s) {
    return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }

  // Note: avoid lookbehind for broader iOS Safari compatibility; check boundary manually.
  const MARKER_RE = new RegExp('(' + ALL_MARKERS.map(escapeRegex).join('|') + ')', 'g');
  const SPLASH_TOKEN_RE = /([A-Za-z_][A-Za-z0-9_]{2,78}(?:[Ss]plash|AdSplash)[A-Za-z0-9_]{0,40})/g;
  const OBJC_CLASS_PREFIX_RE = /^(?:[A-Z]{2,}[A-Za-z0-9_]*|_TtC\d+)/;
  const SPLASH_SUFFIX_RE = /(?:Ad|View|Manager|Controller|Loader|Provider|Handler|SDK)$/;

  const ZIP_SLICE_SIZE = 256 * 1024; // 256 KB bounded read window
  const CD_WINDOW_SIZE = 2 * 1024 * 1024; // 2 MB bounded Central Directory window
  const MAX_CD_CARRY_BYTES = 256 * 1024; // 256 KB max single CD record
  const MAX_RETAINED_ENTRIES = 10000;
  const MAX_SPLASH_TOKENS = 2000;
  const MAX_PLIST_BYTES = 8 * 1024 * 1024; // 8 MB safety cap for Info.plist
  const MAX_LOAD_CMDS_BYTES = 2 * 1024 * 1024; // 2 MB cap for Mach-O load commands
  const TAIL_CAP = 256;

  const CRC32_TABLE = (function () {
    const tbl = new Uint32Array(256);
    for (let i = 0; i < 256; i++) {
      let c = i;
      for (let k = 0; k < 8; k++) {
        c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
      }
      tbl[i] = c >>> 0;
    }
    return tbl;
  })();

  function crc32Update(crc, chunk) {
    let c = crc >>> 0;
    for (let i = 0; i < chunk.length; i++) {
      c = CRC32_TABLE[(c ^ chunk[i]) & 0xff] ^ (c >>> 8);
    }
    return c >>> 0;
  }

  function isRelevantIPAEntry(name) {
    return (
      /^Payload\/[^/]+\.app\/Info\.plist$/.test(name) ||
      /^Payload\/[^/]+\.app\/[^/]+$/.test(name) ||
      /^Payload\/[^/]+\.app\/Frameworks\/[^/]+\.(?:framework\/[^/]+|dylib)$/.test(name)
    );
  }

  function isWordCharCode(c) {
    return (
      (c >= 65 && c <= 90) || // A-Z
      (c >= 97 && c <= 122) || // a-z
      (c >= 48 && c <= 57) || // 0-9
      c === 95 // _
    );
  }

  function isPlausibleSplashClass(token) {
    if (KNOWN_L2_CLASS_SET.has(token)) return false;
    if (token.length < 6 || token.length > 96) return false;
    const lower = token.toLowerCase();
    for (let i = 0; i < NOISE_SUBSTRINGS.length; i++) {
      if (lower.includes(NOISE_SUBSTRINGS[i])) return false;
    }
    if (OBJC_CLASS_PREFIX_RE.test(token)) return true;
    if (SPLASH_SUFFIX_RE.test(token)) return true;
    return false;
  }

  function yieldToUI() {
    return new Promise((resolve) => setTimeout(resolve, 0));
  }

  async function readFileSlice(file, start, end) {
    const safeStart = Math.max(0, Number(start));
    const safeEnd = Math.min(file.size, Number(end));
    if (safeEnd <= safeStart) return new Uint8Array(0);
    const buf = await file.slice(safeStart, safeEnd).arrayBuffer();
    return new Uint8Array(buf);
  }

  function readUint64LEAsBigInt(view, offset) {
    const lo = BigInt(view.getUint32(offset, true));
    const hi = BigInt(view.getUint32(offset + 4, true));
    return (hi << 32n) | lo;
  }

  function safeBigIntToNumber(bi, label) {
    if (bi > BigInt(Number.MAX_SAFE_INTEGER)) {
      throw new Error(`${label} exceeds safe integer range`);
    }
    return Number(bi);
  }

  /**
   * Parse ZIP Central Directory via File.slice() without loading the whole IPA.
   */
  async function readZipEntries(file) {
    if (file.size < 22) {
      throw new Error('文件过小，不是有效的 .ipa / ZIP 压缩包');
    }

    const tailSize = Math.min(file.size, 65557);
    const tailOffset = file.size - tailSize;
    const tail = await readFileSlice(file, tailOffset, file.size);
    const tailView = new DataView(tail.buffer, tail.byteOffset, tail.byteLength);

    let eocdPosInTail = -1;
    for (let i = tail.length - 22; i >= 0; i--) {
      if (tailView.getUint32(i, true) === 0x06054b50) {
        const commentLen = tailView.getUint16(i + 20, true);
        if (i + 22 + commentLen === tail.length) {
          eocdPosInTail = i;
          break;
        }
      }
    }

    if (eocdPosInTail === -1) {
      throw new Error('未找到 ZIP EOCD 目录尾标识，文件可能损坏或并非 .ipa');
    }

    let cdSize = BigInt(tailView.getUint32(eocdPosInTail + 12, true));
    let cdOffset = BigInt(tailView.getUint32(eocdPosInTail + 16, true));
    let totalEntries = BigInt(tailView.getUint16(eocdPosInTail + 10, true));

    // Check for Zip64 EOCD Locator (20 bytes immediately preceding EOCD)
    const eocdAbsPos = tailOffset + eocdPosInTail;
    if (eocdAbsPos >= 20) {
      let locBytes = null;
      if (eocdPosInTail >= 20) {
        locBytes = tail.subarray(eocdPosInTail - 20, eocdPosInTail);
      } else {
        locBytes = await readFileSlice(file, eocdAbsPos - 20, eocdAbsPos);
      }
      const locView = new DataView(locBytes.buffer, locBytes.byteOffset, locBytes.byteLength);
      if (locView.getUint32(0, true) === 0x07064b50) {
        const z64Offset = safeBigIntToNumber(readUint64LEAsBigInt(locView, 8), 'Zip64 EOCD offset');
        const z64Bytes = await readFileSlice(file, z64Offset, z64Offset + 56);
        if (z64Bytes.length >= 56) {
          const z64View = new DataView(z64Bytes.buffer, z64Bytes.byteOffset, z64Bytes.byteLength);
          if (z64View.getUint32(0, true) === 0x06064b50) {
            totalEntries = readUint64LEAsBigInt(z64View, 32);
            cdSize = readUint64LEAsBigInt(z64View, 40);
            cdOffset = readUint64LEAsBigInt(z64View, 48);
          }
        }
      }
    }

    const cdStart = safeBigIntToNumber(cdOffset, 'Central Directory offset');
    const cdLen = safeBigIntToNumber(cdSize, 'Central Directory size');
    const cdEnd = cdStart + cdLen;
    if (cdEnd > file.size || cdStart < 0) {
      throw new Error('ZIP Central Directory 偏移越界');
    }

    const entries = [];
    const utf8 = new TextDecoder('utf-8');
    let cursor = cdStart;
    let carry = new Uint8Array(0);
    let needMoreData = true;

    while (cursor < cdEnd || carry.length > 0) {
      let buf = carry;
      if (cursor < cdEnd && (needMoreData || buf.length < 46)) {
        const nextEnd = Math.min(cdEnd, cursor + CD_WINDOW_SIZE);
        const chunk = await readFileSlice(file, cursor, nextEnd);
        cursor = nextEnd;
        if (carry.length > 0) {
          const merged = new Uint8Array(carry.length + chunk.length);
          merged.set(carry, 0);
          merged.set(chunk, carry.length);
          buf = merged;
        } else {
          buf = chunk;
        }
        needMoreData = false;
      }

      let pos = 0;
      const view = new DataView(buf.buffer, buf.byteOffset, buf.byteLength);
      while (pos + 46 <= buf.length) {
        const sig = view.getUint32(pos, true);
        if (sig !== 0x02014b50) {
          throw new Error('Central Directory 记录头损坏');
        }
        const flags = view.getUint16(pos + 8, true);
        const method = view.getUint16(pos + 10, true);
        const crc32 = view.getUint32(pos + 16, true);
        let compSize = BigInt(view.getUint32(pos + 20, true));
        let uncompSize = BigInt(view.getUint32(pos + 24, true));
        const nameLen = view.getUint16(pos + 28, true);
        const extraLen = view.getUint16(pos + 30, true);
        const commentLen = view.getUint16(pos + 32, true);
        let localOffset = BigInt(view.getUint32(pos + 42, true));

        const recordLen = 46 + nameLen + extraLen + commentLen;
        if (recordLen > MAX_CD_CARRY_BYTES) {
          throw new Error('Central Directory 单条记录长度异常');
        }
        if (pos + recordLen > buf.length) {
          needMoreData = true;
          break;
        }

        const nameBytes = buf.subarray(pos + 46, pos + 46 + nameLen);
        const name = utf8.decode(nameBytes);

        // Parse Zip64 extra field (0x0001) if any 32-bit sentinel is 0xFFFFFFFF
        if (
          extraLen >= 4 &&
          (uncompSize === 0xffffffffn || compSize === 0xffffffffn || localOffset === 0xffffffffn)
        ) {
          let exPos = pos + 46 + nameLen;
          const exEnd = exPos + extraLen;
          while (exPos + 4 <= exEnd) {
            const headerId = view.getUint16(exPos, true);
            const dataSize = view.getUint16(exPos + 2, true);
            const dataStart = exPos + 4;
            if (dataStart + dataSize > exEnd) break;
            if (headerId === 0x0001) {
              let fieldPos = dataStart;
              if (uncompSize === 0xffffffffn && fieldPos + 8 <= dataStart + dataSize) {
                uncompSize = readUint64LEAsBigInt(view, fieldPos);
                fieldPos += 8;
              }
              if (compSize === 0xffffffffn && fieldPos + 8 <= dataStart + dataSize) {
                compSize = readUint64LEAsBigInt(view, fieldPos);
                fieldPos += 8;
              }
              if (localOffset === 0xffffffffn && fieldPos + 8 <= dataStart + dataSize) {
                localOffset = readUint64LEAsBigInt(view, fieldPos);
                fieldPos += 8;
              }
              break;
            }
            exPos = dataStart + dataSize;
          }
        }

        if (isRelevantIPAEntry(name) && entries.length < MAX_RETAINED_ENTRIES) {
          entries.push({
            name,
            flags,
            method,
            crc32,
            compressedSize: safeBigIntToNumber(compSize, 'compressedSize'),
            uncompressedSize: safeBigIntToNumber(uncompSize, 'uncompressedSize'),
            localHeaderOffset: safeBigIntToNumber(localOffset, 'localHeaderOffset'),
          });
        }

        pos += recordLen;
      }

      if (pos < buf.length && pos + 46 > buf.length) {
        needMoreData = true;
      }
      if (pos === 0 && cursor >= cdEnd && buf.length > 0) {
        throw new Error('Central Directory 记录被截断');
      }
      if (pos === 0 && needMoreData && cursor >= cdEnd) {
        throw new Error('Central Directory 记录不完整');
      }
      carry = pos < buf.length ? buf.slice(pos) : new Uint8Array(0);
      if (carry.length > MAX_CD_CARRY_BYTES) {
        throw new Error('Central Directory 跨窗口缓存超限');
      }
      if (cursor >= cdEnd && carry.length === 0) break;
    }

    return { entries, totalEntries: Number(totalEntries) };
  }

  async function resolveEntryDataRange(file, entry) {
    const lh = await readFileSlice(file, entry.localHeaderOffset, entry.localHeaderOffset + 30);
    if (lh.length < 30) {
      throw new Error(`无法读取 Local Header: ${entry.name}`);
    }
    const view = new DataView(lh.buffer, lh.byteOffset, lh.byteLength);
    if (view.getUint32(0, true) !== 0x04034b50) {
      throw new Error(`Local Header 签名无效: ${entry.name}`);
    }
    const nameLen = view.getUint16(26, true);
    const extraLen = view.getUint16(28, true);
    const dataStart = entry.localHeaderOffset + 30 + nameLen + extraLen;
    const dataEnd = dataStart + entry.compressedSize;
    if (dataEnd > file.size) {
      throw new Error(`ZIP 数据范围越界: ${entry.name}`);
    }
    return { dataStart, dataEnd };
  }

  /**
   * Stream an entry (method 0 stored or method 8 deflate) in bounded chunks with CRC-32 + exact length check.
   */
  async function streamZipEntry(file, entry, onChunk, onProgress, signal) {
    const { dataStart, dataEnd } = await resolveEntryDataRange(file, entry);
    if (entry.method !== 0 && entry.method !== 8) {
      throw new Error(`不支持的 ZIP 压缩方式 (${entry.method}): ${entry.name}`);
    }

    let decompressedBytes = 0;
    let crc = 0xffffffff;
    const maxExpected = entry.uncompressedSize > 0 ? entry.uncompressedSize : Number.MAX_SAFE_INTEGER;
    let aborted = false;
    let sinceDecompYield = 0;

    const throwIfAborted = () => {
      if (signal && signal.aborted) {
        aborted = true;
        const err = new Error('扫描已取消');
        err.name = 'AbortError';
        throw err;
      }
    };

    const handleChunk = (chunk) => {
      if (aborted || chunk.length === 0) return;
      decompressedBytes += chunk.length;
      sinceDecompYield += chunk.length;
      if (entry.uncompressedSize >= 0 && decompressedBytes > maxExpected) {
        aborted = true;
        throw new Error(`解压字节数超出声明大小: ${entry.name}`);
      }
      crc = crc32Update(crc, chunk);
      if (onChunk(chunk) === false) {
        aborted = true;
      }
    };

    if (entry.method === 0) {
      let pos = dataStart;
      while (pos < dataEnd && !aborted) {
        throwIfAborted();
        const next = Math.min(dataEnd, pos + ZIP_SLICE_SIZE);
        const slice = await readFileSlice(file, pos, next);
        handleChunk(slice);
        pos = next;
        if (onProgress) onProgress(pos - dataStart, entry.compressedSize);
        if (sinceDecompYield >= 1024 * 1024) {
          sinceDecompYield = 0;
          await yieldToUI();
        }
      }
    } else {
      const inflater = new root.AutoSkipInflate.RawDeflateStream((outChunk) => {
        handleChunk(outChunk);
        if (aborted) inflater.abort();
      }, 65536);

      let pos = dataStart;
      while (pos < dataEnd && !aborted && !inflater.done) {
        throwIfAborted();
        const next = Math.min(dataEnd, pos + ZIP_SLICE_SIZE);
        const slice = await readFileSlice(file, pos, next);
        inflater.push(slice);
        pos = next;
        if (onProgress) onProgress(pos - dataStart, entry.compressedSize);
        if (sinceDecompYield >= 1024 * 1024) {
          sinceDecompYield = 0;
          await yieldToUI();
        }
      }
      if (!aborted) {
        inflater.finish();
      }
    }

    throwIfAborted();
    if (!aborted) {
      if (decompressedBytes !== entry.uncompressedSize) {
        throw new Error(`ZIP 条目长度校验失败 (${decompressedBytes} != ${entry.uncompressedSize}): ${entry.name}`);
      }
      if (entry.crc32 !== undefined) {
        const finalCrc = (crc ^ 0xffffffff) >>> 0;
        if (finalCrc !== (entry.crc32 >>> 0)) {
          throw new Error(`ZIP 条目 CRC-32 校验失败: ${entry.name}`);
        }
      }
    }
  }

  async function readSmallZipEntry(file, entry, maxBytes, signal) {
    if (entry.uncompressedSize > maxBytes) {
      throw new Error(`${entry.name} 体积过大 (${entry.uncompressedSize} B)`);
    }
    const chunks = [];
    let total = 0;
    await streamZipEntry(file, entry, (chunk) => {
      total += chunk.length;
      if (total > maxBytes) {
        throw new Error(`${entry.name} 解压体积超限`);
      }
      chunks.push(new Uint8Array(chunk));
    }, null, signal);
    const out = new Uint8Array(total);
    let offset = 0;
    for (const c of chunks) {
      out.set(c, offset);
      offset += c.length;
    }
    return out;
  }

  function cpuTypeLabel(cputype, cpusubtype) {
    if (cputype === 0x0100000c) {
      return (cpusubtype & 0x00ffffff) === 2 ? 'arm64e' : 'arm64';
    }
    if (cputype === 0x01000007) return 'x86_64';
    if (cputype === 0x0000000c) return 'armv7';
    if (cputype === 0x00000007) return 'i386';
    return `0x${cputype.toString(16)}`;
  }

  function platformLabel(platformId) {
    if (platformId === 2) return 'iOS';
    if (platformId === 7) return 'iOS Simulator';
    if (platformId === 1) return 'macOS';
    if (platformId === 6) return 'Mac Catalyst';
    if (platformId === 3) return 'tvOS';
    if (platformId === 4) return 'watchOS';
    if (platformId === 11) return 'visionOS';
    if (platformId === 12) return 'visionOS Simulator';
    return `platform(${platformId})`;
  }

  /**
   * Parse Mach-O header, platform & encryption info from a contiguous buffer starting at a Mach-O slice.
   */
  function parseMachOSliceHeader(buf) {
    if (buf.length < 32) {
      return { needMoreBytes: 32 };
    }
    const view = new DataView(buf.buffer, buf.byteOffset, buf.byteLength);
    const magic = view.getUint32(0, true);
    const is64 = magic === 0xfeedfacf;
    const is32 = magic === 0xfeedface;
    if (!is64 && !is32) {
      return { error: `未知 Mach-O 魔数 0x${magic.toString(16)}` };
    }

    const cputype = view.getUint32(4, true);
    const cpusubtype = view.getUint32(8, true);
    const filetype = view.getUint32(12, true);
    const ncmds = view.getUint32(16, true);
    const sizeofcmds = view.getUint32(20, true);
    const headerSize = is64 ? 32 : 28;

    if (sizeofcmds > MAX_LOAD_CMDS_BYTES) {
      return { error: `Mach-O Load Commands 体积异常 (${sizeofcmds} B)` };
    }
    if (headerSize + sizeofcmds > buf.length) {
      return {
        needMoreBytes: headerSize + sizeofcmds,
        is64,
        cputype,
        cpusubtype,
      };
    }

    let cryptCmd = null;
    let cryptid = null;
    let cryptoff = null;
    let cryptsize = null;
    let hasCodeSignature = false;
    let platform = null; // null if unknown, 'iOS' if verified device iOS, else e.g. 'iOS Simulator'
    let isSimulatorOrNonIOS = false;

    let cmdPos = headerSize;
    const cmdEnd = headerSize + sizeofcmds;
    let parsedCmds = 0;
    for (let i = 0; i < ncmds; i++) {
      if (cmdPos + 8 > cmdEnd) {
        return { error: 'Mach-O Load Commands 表被截断' };
      }
      const cmd = view.getUint32(cmdPos, true);
      const cmdsize = view.getUint32(cmdPos + 4, true);
      if (cmdsize < 8 || cmdPos + cmdsize > cmdEnd) {
        return { error: 'Mach-O Load Command 尺寸越界' };
      }

      if (cmd === 0x21 && cmdsize >= 20) {
        // LC_ENCRYPTION_INFO
        cryptCmd = 'LC_ENCRYPTION_INFO';
        cryptoff = view.getUint32(cmdPos + 8, true);
        cryptsize = view.getUint32(cmdPos + 12, true);
        cryptid = view.getUint32(cmdPos + 16, true);
      } else if (cmd === 0x2c && cmdsize >= 24) {
        // LC_ENCRYPTION_INFO_64
        cryptCmd = 'LC_ENCRYPTION_INFO_64';
        cryptoff = view.getUint32(cmdPos + 8, true);
        cryptsize = view.getUint32(cmdPos + 12, true);
        cryptid = view.getUint32(cmdPos + 16, true);
      } else if (cmd === 0x32 && cmdsize >= 24) {
        // LC_BUILD_VERSION
        const platId = view.getUint32(cmdPos + 8, true);
        platform = platformLabel(platId);
        if (platId !== 2) {
          isSimulatorOrNonIOS = true;
        }
      } else if (cmd === 0x24 && cmdsize >= 16) {
        // LC_VERSION_MIN_IPHONEOS
        if (!platform) platform = 'iOS';
      } else if (cmd === 0x25 && cmdsize >= 16) {
        // LC_VERSION_MIN_MACOSX
        if (!platform) platform = 'macOS';
        isSimulatorOrNonIOS = true;
      } else if (cmd === 0x1d) {
        hasCodeSignature = true;
      }

      cmdPos += cmdsize;
      parsedCmds++;
    }
    if (parsedCmds !== ncmds) {
      return { error: 'Mach-O Load Commands 数量不完整' };
    }

    return {
      is64,
      cputype,
      cpusubtype,
      filetype,
      arch: cpuTypeLabel(cputype, cpusubtype),
      platform: platform || 'iOS',
      isIOSDevice: filetype === 2 && !isSimulatorOrNonIOS,
      isSimulatorOrNonIOS,
      ncmds,
      sizeofcmds,
      cryptCmd,
      cryptid,
      cryptoff,
      cryptsize,
      hasCodeSignature,
    };
  }

  /**
   * Parse Fat/Universal Mach-O header starting at offset 0.
   */
  function parseFatHeader(buf, totalSize) {
    if (buf.length < 8) return null;
    const view = new DataView(buf.buffer, buf.byteOffset, buf.byteLength);
    const magicBE = view.getUint32(0, false);
    if (magicBE !== 0xcafebabe && magicBE !== 0xcafebabf) {
      return null;
    }
    const isFat64 = magicBE === 0xcafebabf;
    const nfat = view.getUint32(4, false);
    if (nfat === 0 || nfat > 32) {
      // Java class files also use 0xCAFEBABE, whereas Mach-O Fat never has >32 slices
      return null;
    }
    const recSize = isFat64 ? 32 : 20;
    const tableEnd = 8 + nfat * recSize;
    if (buf.length < tableEnd) {
      return { needMoreBytes: tableEnd };
    }

    const slices = [];
    for (let i = 0; i < nfat; i++) {
      const off = 8 + i * recSize;
      const cputype = view.getUint32(off, false);
      const cpusubtype = view.getUint32(off + 4, false);
      let sliceOffset;
      let sliceSize;
      if (isFat64) {
        const hiO = BigInt(view.getUint32(off + 8, false));
        const loO = BigInt(view.getUint32(off + 12, false));
        const hiS = BigInt(view.getUint32(off + 16, false));
        const loS = BigInt(view.getUint32(off + 20, false));
        sliceOffset = safeBigIntToNumber((hiO << 32n) | loO, 'Fat64 slice offset');
        sliceSize = safeBigIntToNumber((hiS << 32n) | loS, 'Fat64 slice size');
      } else {
        sliceOffset = view.getUint32(off + 8, false);
        sliceSize = view.getUint32(off + 12, false);
      }
      if (totalSize > 0 && sliceOffset + sliceSize > totalSize) {
        continue;
      }
      slices.push({
        cputype,
        cpusubtype,
        arch: cpuTypeLabel(cputype, cpusubtype),
        offset: sliceOffset,
        size: sliceSize,
      });
    }

    return { isFat: true, slices };
  }

  /**
   * Single-pass Mach-O inspector fed sequentially by decompressed/stored chunks.
   */
  class MachOStreamInspector {
    constructor(totalUncompressedSize) {
      this.totalSize = totalUncompressedSize;
      this.streamPos = 0;
      this.fatChecked = false;
      this.fatInfo = null;
      this.selectedSlice = null;
      this.targetOffset = 0;
      this.targetEnd = totalUncompressedSize > 0 ? totalUncompressedSize : Number.MAX_SAFE_INTEGER;
      this.headerBuf = new Uint8Array(0);
      this.neededHeaderBytes = 32;
      this.machoResult = null;
      this.error = null;
    }

    _appendHeaderBuf(slice) {
      if (!slice || slice.length === 0) return;
      const merged = new Uint8Array(this.headerBuf.length + slice.length);
      merged.set(this.headerBuf, 0);
      merged.set(slice, this.headerBuf.length);
      this.headerBuf = merged;
    }

    feed(chunk) {
      if (this.machoResult || this.error || chunk.length === 0) {
        this.streamPos += chunk.length;
        return;
      }

      const chunkStart = this.streamPos;
      const chunkEnd = chunkStart + chunk.length;
      this.streamPos = chunkEnd;

      // Step 1: check Fat header at byte 0
      if (!this.fatChecked) {
        const take = Math.min(chunk.length, 4096 - this.headerBuf.length);
        if (take > 0) this._appendHeaderBuf(chunk.subarray(0, take));
        if (this.headerBuf.length < 8) return;

        const fat = parseFatHeader(this.headerBuf, this.totalSize);
        if (fat && fat.needMoreBytes) {
          if (this.headerBuf.length < fat.needMoreBytes) return;
        }
        this.fatChecked = true;

        if (fat && fat.isFat) {
          this.fatInfo = fat;
          // Prefer standard arm64 (subtype 0), fallback to any arm64 (e.g. arm64e)
          const arm64Slices = fat.slices.filter((s) => s.cputype === 0x0100000c);
          const chosen =
            arm64Slices.find((s) => (s.cpusubtype & 0x00ffffff) === 0) ||
            arm64Slices[0] ||
            null;

          if (!chosen) {
            this.machoResult = {
              isFat: true,
              architectures: fat.slices.map((s) => s.arch),
              hasArm64: false,
              isIOSDevice: false,
              arch: fat.slices.map((s) => s.arch).join(', ') || 'unknown',
              cryptid: null,
              cryptCmd: null,
            };
            this.headerBuf = new Uint8Array(0);
            return;
          }

          this.selectedSlice = chosen;
          this.targetOffset = chosen.offset;
          this.targetEnd = chosen.offset + chosen.size;
          this.headerBuf = new Uint8Array(0);

          if (chunkEnd > this.targetOffset) {
            const relStart = Math.max(0, this.targetOffset - chunkStart);
            const relEnd = Math.min(chunk.length, this.targetEnd - chunkStart);
            this._consumeTargetBytes(chunk.subarray(relStart, relEnd));
          }
          return;
        }
        // Not Fat: Thin Mach-O starting at offset 0 -> headerBuf already holds [0..take).
        // Parse header size first before capping, and feed remaining slice bytes cleanly.
        this._consumeTargetBytes(take < chunk.length ? chunk.subarray(take) : new Uint8Array(0));
        return;
      }

      // Step 2: accumulate bytes from targetOffset onward
      if (chunkEnd <= this.targetOffset) {
        return; // still discarding pre-slice data (e.g., x86_64/armv7 slice)
      }
      const relStart = Math.max(0, this.targetOffset - chunkStart);
      const relEnd = Math.min(chunk.length, this.targetEnd - chunkStart);
      if (relEnd > relStart) {
        this._consumeTargetBytes(chunk.subarray(relStart, relEnd));
      }
    }

    _consumeTargetBytes(slice) {
      let pos = 0;
      while (!this.machoResult && !this.error) {
        if (this.headerBuf.length < this.neededHeaderBytes) {
          const remaining = slice.length - pos;
          if (remaining <= 0) break;
          const take = Math.min(remaining, this.neededHeaderBytes - this.headerBuf.length);
          this._appendHeaderBuf(slice.subarray(pos, pos + take));
          pos += take;
        }
        if (this.headerBuf.length < this.neededHeaderBytes) {
          break;
        }
        const prevNeeded = this.neededHeaderBytes;
        this._tryParseThinHeader();
        if (this.machoResult || this.error || this.neededHeaderBytes <= prevNeeded) {
          break;
        }
      }
    }

    _tryParseThinHeader() {
      const parsed = parseMachOSliceHeader(this.headerBuf);
      if (parsed.needMoreBytes) {
        if (parsed.needMoreBytes > MAX_LOAD_CMDS_BYTES + 64) {
          this.error = 'Mach-O Load Commands 体积超限';
          this.headerBuf = new Uint8Array(0);
          return;
        }
        this.neededHeaderBytes = parsed.needMoreBytes;
        return;
      }
      if (parsed.error) {
        this.error = parsed.error;
        this.headerBuf = new Uint8Array(0);
        return;
      }
      const allArchs = this.fatInfo
        ? this.fatInfo.slices.map((s) => s.arch)
        : [parsed.arch];

      this.machoResult = {
        isFat: Boolean(this.fatInfo),
        architectures: allArchs,
        hasArm64: parsed.cputype === 0x0100000c,
        filetype: parsed.filetype,
        platform: parsed.platform,
        isIOSDevice: parsed.isIOSDevice,
        isSimulatorOrNonIOS: parsed.isSimulatorOrNonIOS,
        arch: parsed.arch,
        cryptCmd: parsed.cryptCmd,
        cryptid: parsed.cryptid,
        cryptoff: parsed.cryptoff,
        cryptsize: parsed.cryptsize,
        hasCodeSignature: parsed.hasCodeSignature,
        sliceOffset: this.targetOffset,
        sliceSize: this.targetEnd - this.targetOffset,
      };
      // Release header buffer immediately
      this.headerBuf = new Uint8Array(0);
    }
  }

  /**
   * Bounded-memory chunk byte scanner with fixed 256-byte copied tail (no subarray backing retention).
   */
  class ChunkByteScanner {
    constructor(foundMarkers, splashCounts) {
      this.foundMarkers = foundMarkers;
      this.splashCounts = splashCounts;
      this.tailBuf = new Uint8Array(TAIL_CAP);
      this.tailLen = 0;
      this.latin1 = new TextDecoder('latin1');
    }

    _scanTextWithBounds(text, leftIsBoundarySafe, rightIsBoundarySafe, filterFn) {
      MARKER_RE.lastIndex = 0;
      let m;
      while ((m = MARKER_RE.exec(text)) !== null) {
        const s = m.index;
        const e = s + m[0].length;
        if (!filterFn(s, e)) continue;
        if (s === 0 && !leftIsBoundarySafe) continue;
        if (s > 0 && isWordCharCode(text.charCodeAt(s - 1))) continue;
        if (e === text.length && !rightIsBoundarySafe) continue;
        if (e < text.length && isWordCharCode(text.charCodeAt(e))) continue;
        this.foundMarkers.add(m[1]);
      }

      SPLASH_TOKEN_RE.lastIndex = 0;
      while ((m = SPLASH_TOKEN_RE.exec(text)) !== null) {
        const s = m.index;
        const e = s + m[0].length;
        if (!filterFn(s, e)) continue;
        if (s === 0 && !leftIsBoundarySafe) continue;
        if (s > 0 && isWordCharCode(text.charCodeAt(s - 1))) continue;
        if (e === text.length && !rightIsBoundarySafe) continue;
        if (e < text.length && isWordCharCode(text.charCodeAt(e))) continue;
        const tok = m[1];
        if (isPlausibleSplashClass(tok)) {
          if (this.splashCounts.has(tok) || this.splashCounts.size < MAX_SPLASH_TOKENS) {
            this.splashCounts.set(tok, (this.splashCounts.get(tok) || 0) + 1);
          }
        }
      }
    }

    feed(chunk) {
      if (!chunk || chunk.length === 0) return;

      // 1. Scan boundary seam (prevTail + prefix of current chunk) for tokens touching tailLen
      if (this.tailLen > 0) {
        const headLen = Math.min(TAIL_CAP, chunk.length);
        const seam = new Uint8Array(this.tailLen + headLen);
        seam.set(this.tailBuf.subarray(0, this.tailLen), 0);
        seam.set(chunk.subarray(0, headLen), this.tailLen);
        const seamText = this.latin1.decode(seam);
        const seamBoundary = this.tailLen;
        this._scanTextWithBounds(
          seamText,
          true,
          false,
          (s, e) => s <= seamBoundary && e >= seamBoundary
        );
      }

      // 2. Scan interior of current chunk (tokens touching index 0 or chunk.length are handled by seam/finish)
      if (chunk.length > 0) {
        const text = this.latin1.decode(chunk);
        const startMin = this.tailLen > 0 ? 1 : 0;
        this._scanTextWithBounds(
          text,
          this.tailLen === 0,
          false,
          (s) => s >= startMin
        );
      }

      // 3. Copy last up-to-256 bytes into fixed tailBuf (never retain chunk reference)
      if (chunk.length >= TAIL_CAP) {
        this.tailBuf.set(chunk.subarray(chunk.length - TAIL_CAP), 0);
        this.tailLen = TAIL_CAP;
      } else {
        const keep = Math.min(this.tailLen, TAIL_CAP - chunk.length);
        if (keep > 0) {
          this.tailBuf.copyWithin(0, this.tailLen - keep, this.tailLen);
        }
        this.tailBuf.set(chunk, keep);
        this.tailLen = keep + chunk.length;
      }
    }

    finish() {
      if (this.tailLen > 0) {
        const text = this.latin1.decode(this.tailBuf.subarray(0, this.tailLen));
        const endPos = this.tailLen;
        this._scanTextWithBounds(text, true, true, (_s, e) => e === endPos);
        this.tailLen = 0;
      }
    }
  }

  function matchSdkGroups(foundMarkers, frameworkNames, groupMap) {
    const fwLower = new Set(frameworkNames.map((f) => f.toLowerCase()));
    const matched = [];
    for (const [label, markers] of Object.entries(groupMap)) {
      let hit = false;
      for (const m of markers) {
        if (foundMarkers.has(m) || fwLower.has(m.toLowerCase())) {
          hit = true;
          break;
        }
      }
      if (hit) matched.push(label);
    }
    return matched;
  }

  async function inspectIPAFile(file, options = {}) {
    const onProgress = typeof options.onProgress === 'function' ? options.onProgress : () => {};
    const scanFrameworks = options.scanFrameworks !== false;
    const maxCandidates = options.maxCandidates || 15;
    const signal = options.signal || null;

    const throwIfAborted = () => {
      if (signal && signal.aborted) {
        const err = new Error('扫描已取消');
        err.name = 'AbortError';
        throw err;
      }
    };

    throwIfAborted();
    onProgress({ stage: 'zip', message: '正在读取 IPA 中央目录索引（按需切片，不加载整包）...', percent: 5 });
    const { entries } = await readZipEntries(file);
    throwIfAborted();

    // Find Payload/<App>.app/Info.plist
    const plistCandidates = entries
      .filter((e) => /^Payload\/[^/]+\.app\/Info\.plist$/.test(e.name))
      .sort((a, b) => a.name.length - b.name.length);

    if (plistCandidates.length === 0) {
      return {
        ok: false,
        verdict: 'INVALID',
        verdictTitle: '结构异常：未找到 Payload/*.app/Info.plist',
        verdictDetail: '该文件缺少标准 iOS App Bundle 目录结构，请确认选择的是标准 .ipa 安装包。',
        fileName: file.name,
        fileSize: file.size,
      };
    }

    const plistEntry = plistCandidates[0];
    const appRoot = plistEntry.name.slice(0, -'Info.plist'.length);

    onProgress({ stage: 'plist', message: '正在解析 Info.plist 元数据...', percent: 15 });
    const plistBytes = await readSmallZipEntry(file, plistEntry, MAX_PLIST_BYTES, signal);
    const plist = root.AutoSkipPlist.parsePlistBytes(plistBytes);

    const appName = String(plist.CFBundleDisplayName || plist.CFBundleName || '-');
    const bundleId = String(plist.CFBundleIdentifier || '-');
    const shortVer = String(plist.CFBundleShortVersionString || '?');
    const buildVer = String(plist.CFBundleVersion || '');
    const version = buildVer && buildVer !== shortVer ? `${shortVer} (${buildVer})` : shortVer;
    const executableName = String(plist.CFBundleExecutable || '');
    const minOS = String(plist.MinimumOSVersion || '-');

    // Collect embedded Frameworks/ and dylibs
    const fwPrefix = `${appRoot}Frameworks/`;
    const fwSet = new Set();
    const fwEntries = [];
    for (const e of entries) {
      if (!e.name.startsWith(fwPrefix)) continue;
      const rel = e.name.slice(fwPrefix.length);
      if (!rel || rel.endsWith('/')) continue;
      const parts = rel.split('/');
      const top = parts[0];
      if (top.endsWith('.framework')) {
        const fwBase = top.slice(0, -'.framework'.length);
        fwSet.add(fwBase);
        if (parts.length === 2 && parts[1] === fwBase) {
          fwEntries.push(e);
        }
      } else if (top.endsWith('.dylib') && parts.length === 1) {
        fwSet.add(top);
        fwEntries.push(e);
      }
    }
    const frameworks = Array.from(fwSet).sort((a, b) => a.toLowerCase().localeCompare(b.toLowerCase()));

    const mainEntryName = executableName ? `${appRoot}${executableName}` : '';
    const mainEntry = mainEntryName ? entries.find((e) => e.name === mainEntryName) : null;

    if (!mainEntry) {
      return {
        ok: false,
        verdict: 'INVALID',
        verdictTitle: '结构异常：未找到主二进制可执行文件',
        verdictDetail: `Info.plist 指定主程序为 "${executableName || '(空)'}"，但压缩包中不存在 ${mainEntryName || '对应文件'}。`,
        fileName: file.name,
        fileSize: file.size,
        appName,
        bundleId,
        version,
        executableName: executableName || '-',
        minOS,
        frameworks,
      };
    }

    onProgress({ stage: 'macho', message: `正在流式校验 Mach-O 架构与 cryptid（${executableName}）...`, percent: 25 });

    const foundMarkers = new Set();
    const splashCounts = new Map();
    const scanner = new ChunkByteScanner(foundMarkers, splashCounts);
    const machoInspector = new MachOStreamInspector(mainEntry.uncompressedSize);

    // Fast path: if method === 0 (Stored) and Fat, we can still stream linearly OR parse Fat header first.
    // Streaming linearly guarantees consistent progress + single pass for both Stored & Deflate.
    let scannedBytes = 0;
    const totalToScan = mainEntry.compressedSize + (scanFrameworks ? fwEntries.reduce((s, e) => s + e.compressedSize, 0) : 0);

    await streamZipEntry(
      file,
      mainEntry,
      (chunk) => {
        machoInspector.feed(chunk);
        // If Fat Mach-O has arm64 slice, scan only arm64 slice; otherwise scan whole binary
        if (!machoInspector.fatInfo) {
          scanner.feed(chunk);
        } else if (machoInspector.selectedSlice) {
          const endPos = machoInspector.streamPos;
          const startPos = endPos - chunk.length;
          const sStart = machoInspector.selectedSlice.offset;
          const sEnd = sStart + machoInspector.selectedSlice.size;
          if (endPos > sStart && startPos < sEnd) {
            const relA = Math.max(0, sStart - startPos);
            const relB = Math.min(chunk.length, sEnd - startPos);
            scanner.feed(chunk.subarray(relA, relB));
          }
        }
      },
      (doneBytes) => {
        const pct = 25 + Math.round(((scannedBytes + doneBytes) / Math.max(1, totalToScan)) * 60);
        onProgress({
          stage: 'scan',
          message: `正在流式扫描主二进制 (${(doneBytes / 1048576).toFixed(1)} / ${(mainEntry.compressedSize / 1048576).toFixed(1)} MB)...`,
          percent: Math.min(85, pct),
        });
      },
      signal
    );
    scanner.finish();
    scannedBytes += mainEntry.compressedSize;

    const macho = machoInspector.machoResult;
    if (!macho) {
      throw new Error(machoInspector.error || '无法解析主二进制 Mach-O 头部');
    }

    // Only scan embedded frameworks if decrypted & iOS device arm64
    const isEncrypted = macho.cryptid !== null && macho.cryptid !== 0;
    if (scanFrameworks && macho.hasArm64 && macho.isIOSDevice && !isEncrypted && fwEntries.length > 0) {
      for (let i = 0; i < fwEntries.length; i++) {
        throwIfAborted();
        const fw = fwEntries[i];
        try {
          await streamZipEntry(
            file,
            fw,
            (chunk) => {
              scanner.feed(chunk);
            },
            (doneBytes) => {
              const pct = 25 + Math.round(((scannedBytes + doneBytes) / Math.max(1, totalToScan)) * 70);
              onProgress({
                stage: 'frameworks',
                message: `正在扫描内嵌框架 (${i + 1}/${fwEntries.length}): ${fw.name.split('/').pop()}`,
                percent: Math.min(95, pct),
              });
            },
            signal
          );
          scanner.finish();
        } catch (err) {
          if (err && err.name === 'AbortError') throw err;
          // Reset trailing tail on failed framework binary so bytes never bleed across binaries
          scanner.finish();
        }
        scannedBytes += fw.compressedSize;
      }
    }

    const supportedSdks = matchSdkGroups(foundMarkers, frameworks, SUPPORTED_L2_SDKS);
    const uncoveredSdks = matchSdkGroups(foundMarkers, frameworks, UNCOVERED_AD_SDKS);
    const splashCandidates = Array.from(splashCounts.entries())
      .sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
      .slice(0, maxCandidates)
      .map(([name]) => name);

    let verdict = 'READY';
    let verdictTitle = '✅ 可直接使用（已脱壳 / 未加密 arm64）';
    let verdictDetail = '';

    if (!macho.hasArm64) {
      verdict = 'UNSUPPORTED_ARCH';
      verdictTitle = '⚠️ 非 arm64 架构，无法在真机运行';
      verdictDetail = `检测到的架构切片为：${macho.architectures.join(', ') || '未知'}。iOS 真机与 LiveContainer 需要 arm64 架构（常见为模拟器包或过旧的 32 位包）。`;
    } else if (macho.isSimulatorOrNonIOS) {
      verdict = 'UNSUPPORTED_ARCH';
      verdictTitle = `⚠️ 非 iOS 真机二进制（${macho.platform || 'Simulator'}）`;
      verdictDetail = `虽然包含 arm64 架构，但 Mach-O 平台标记为 ${macho.platform}（如 Apple Silicon iOS 模拟器包），无法安装在 iPhone 真机或 LiveContainer 中。`;
    } else if (!macho.isIOSDevice) {
      verdict = 'INVALID';
      verdictTitle = '⚠️ 主二进制并非有效可执行文件（非 MH_EXECUTE）';
      verdictDetail = `主程序文件类型异常（filetype=${macho.filetype}），请确认打包无误。`;
    } else if (isEncrypted) {
      verdict = 'ENCRYPTED';
      verdictTitle = `🛑 未脱壳拦停（FairPlay 加密，cryptid = ${macho.cryptid}）`;
      verdictDetail =
        '检测到主二进制包含加密标记（cryptid != 0），属于未脱壳的原版应用，无法直接通过 LiveContainer / SideStore 侧载或注入。请使用 iOS 15–17.0 巨魔设备直接用 TrollFools 注入原版，或更换个人合法获取的已脱壳 IPA。';
    } else {
      const l2Hint =
        supportedSdks.length > 0
          ? `命中 ${supportedSdks.length} 个 AutoSkipMVP L2 支持的商业开屏 SDK（${supportedSdks.join('、')}），冷启动预计可触发 L2 零闪烁静音 + L3 兜底。`
          : `未在二进制中发现已知 L2 商业开屏 SDK 特征，将由 L3 极速视图跳过引擎兜底${splashCandidates.length > 0 ? `（检测到 ${splashCandidates.length} 个疑似 *Splash* 类名）` : ''}。`;
      const uncHint =
        uncoveredSdks.length > 0
          ? `另检测到未覆盖 L2 的广告 SDK：${uncoveredSdks.join('、')}，实际主要依赖 L3 识别“跳过”按钮。`
          : '';
      verdictDetail = `${l2Hint}${uncHint ? ' ' + uncHint : ''}`;
    }

    onProgress({ stage: 'done', message: '本地体检完成（全程零上传）', percent: 100 });

    return {
      ok: verdict === 'READY',
      verdict,
      verdictTitle,
      verdictDetail,
      fileName: file.name,
      fileSize: file.size,
      appName,
      bundleId,
      version,
      executableName,
      minOS,
      macho,
      frameworks,
      supportedSdks,
      uncoveredSdks,
      splashCandidates,
      matchedMarkers: Array.from(foundMarkers).sort(),
    };
  }

  root.AutoSkipInspector = {
    SUPPORTED_L2_SDKS,
    UNCOVERED_AD_SDKS,
    inspectIPAFile,
    // Exposed for unit testing:
    _internal: {
      readZipEntries,
      parseFatHeader,
      parseMachOSliceHeader,
      ChunkByteScanner,
      MachOStreamInspector,
      isPlausibleSplashClass,
    },
  };
})(typeof window !== 'undefined' ? window : globalThis);
