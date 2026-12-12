/**
 * PraiaPedido — Gerador Nativo de QR Code (ISO/IEC 18004)
 * 100% offline, zero dependências externas, suporta SVG e Canvas.
 * Implementa codificação Byte Mode com correção de erro nível M (versões 1 a 10).
 */
(function (global) {
  'use strict';

  // Tabelas GF(256) com polinômio primitivo x^8 + x^4 + x^3 + x^2 + 1 (0x11D)
  const GF_EXP = new Uint8Array(512);
  const GF_LOG = new Uint8Array(256);
  (function initGF() {
    let x = 1;
    for (let i = 0; i < 255; i++) {
      GF_EXP[i] = x;
      GF_LOG[x] = i;
      x <<= 1;
      if (x & 0x100) x ^= 0x11d;
    }
    for (let i = 255; i < 512; i++) {
      GF_EXP[i] = GF_EXP[i - 255];
    }
  })();

  function gfMul(a, b) {
    if (a === 0 || b === 0) return 0;
    return GF_EXP[GF_LOG[a] + GF_LOG[b]];
  }

  function rsGeneratorPoly(ecLen) {
    let poly = [1];
    for (let i = 0; i < ecLen; i++) {
      const next = new Array(poly.length + 1).fill(0);
      const factor = GF_EXP[i];
      for (let j = 0; j < poly.length; j++) {
        next[j] ^= poly[j];
        next[j + 1] ^= gfMul(poly[j], factor);
      }
      poly = next;
    }
    return poly;
  }

  function rsComputeRemainder(data, ecLen) {
    const gen = rsGeneratorPoly(ecLen);
    const rem = new Uint8Array(ecLen);
    for (let i = 0; i < data.length; i++) {
      const factor = data[i] ^ rem[0];
      for (let j = 0; j < ecLen - 1; j++) {
        rem[j] = rem[j + 1] ^ gfMul(gen[j + 1], factor);
      }
      rem[ecLen - 1] = gfMul(gen[ecLen], factor);
    }
    return rem;
  }

  // Parâmetros para Nível M (EC Level 00 em formato QR):
  // [totalCodewords, ecCodewordsPerBlock, numBlocksGroup1, dataCwGroup1, numBlocksGroup2, dataCwGroup2]
  const VERSION_SPECS_M = {
    1:  [26,  10, 1, 16, 0, 0],
    2:  [44,  16, 1, 28, 0, 0],
    3:  [70,  26, 1, 44, 0, 0],
    4:  [100, 18, 2, 32, 0, 0],
    5:  [134, 24, 2, 43, 0, 0],
    6:  [172, 16, 4, 27, 0, 0],
    7:  [196, 18, 4, 31, 0, 0],
    8:  [242, 22, 2, 38, 2, 39],
    9:  [292, 22, 3, 36, 2, 37],
    10: [346, 26, 4, 43, 1, 44]
  };

  const ALIGNMENT_PATTERNS = {
    1: [],
    2: [6, 18],
    3: [6, 22],
    4: [6, 26],
    5: [6, 30],
    6: [6, 34],
    7: [6, 22, 38],
    8: [6, 24, 42],
    9: [6, 26, 46],
    10: [6, 28, 50]
  };

  // Format info pré-calculado para EC Level M (00) e máscaras 0..7 (BCH(15,5) XOR 0x5412)
  const FORMAT_BITS_M = [
    0x5412, 0x5125, 0x5e7c, 0x5b4b,
    0x45f9, 0x40ce, 0x4f97, 0x4aa0
  ];

  // Version info (versões >= 7) BCH(18,6)
  const VERSION_BITS = {
    7:  0x07c94,
    8:  0x085bc,
    9:  0x09a99,
    10: 0x0a4d3
  };

  function toUtf8Bytes(str) {
    if (typeof TextEncoder !== 'undefined') {
      return Array.from(new TextEncoder().encode(str));
    }
    const bytes = [];
    for (let i = 0; i < str.length; i++) {
      let c = str.charCodeAt(i);
      if (c < 0x80) bytes.push(c);
      else if (c < 0x800) {
        bytes.push(0xc0 | (c >> 6), 0x80 | (c & 0x3f));
      } else {
        bytes.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 0x3f), 0x80 | (c & 0x3f));
      }
    }
    return bytes;
  }

  function selectVersion(byteLen) {
    for (let v = 1; v <= 10; v++) {
      const spec = VERSION_SPECS_M[v];
      const dataCapacity = spec[2] * spec[3] + spec[4] * spec[5];
      const countBits = v <= 9 ? 8 : 16;
      const neededBits = 4 + countBits + byteLen * 8;
      if (Math.ceil(neededBits / 8) <= dataCapacity) {
        return v;
      }
    }
    return 10;
  }

  function buildCodewords(bytes, version) {
    const spec = VERSION_SPECS_M[version];
    const ecPerBlock = spec[1];
    const g1Blocks = spec[2];
    const g1Data = spec[3];
    const g2Blocks = spec[4];
    const g2Data = spec[5];
    const totalDataCw = g1Blocks * g1Data + g2Blocks * g2Data;

    const bits = [];
    const pushBits = (val, len) => {
      for (let i = len - 1; i >= 0; i--) {
        bits.push((val >>> i) & 1);
      }
    };

    // Mode indicator: Byte = 0100
    pushBits(0b0100, 4);
    const countBits = version <= 9 ? 8 : 16;
    const maxBytes = totalDataCw - (version <= 9 ? 2 : 3);
    const trimmed = bytes.slice(0, maxBytes);
    pushBits(trimmed.length, countBits);
    for (let i = 0; i < trimmed.length; i++) {
      pushBits(trimmed[i], 8);
    }

    // Terminator (até 4 zeros)
    const maxBits = totalDataCw * 8;
    const termLen = Math.min(4, maxBits - bits.length);
    for (let i = 0; i < termLen; i++) bits.push(0);
    while (bits.length % 8 !== 0) bits.push(0);

    // Converte em bytes e preenche com 0xEC / 0x11
    const dataCw = [];
    for (let i = 0; i < bits.length; i += 8) {
      let b = 0;
      for (let j = 0; j < 8; j++) b = (b << 1) | bits[i + j];
      dataCw.push(b);
    }
    let padToggle = true;
    while (dataCw.length < totalDataCw) {
      dataCw.push(padToggle ? 0xec : 0x11);
      padToggle = !padToggle;
    }

    // Divide em blocos e calcula Reed-Solomon
    const dataBlocks = [];
    const ecBlocks = [];
    let offset = 0;
    for (let b = 0; b < g1Blocks; b++) {
      const slice = dataCw.slice(offset, offset + g1Data);
      offset += g1Data;
      dataBlocks.push(slice);
      ecBlocks.push(rsComputeRemainder(slice, ecPerBlock));
    }
    for (let b = 0; b < g2Blocks; b++) {
      const slice = dataCw.slice(offset, offset + g2Data);
      offset += g2Data;
      dataBlocks.push(slice);
      ecBlocks.push(rsComputeRemainder(slice, ecPerBlock));
    }

    // Interleave data codewords + EC codewords
    const finalCw = [];
    const maxDataLen = Math.max(g1Data, g2Data);
    for (let i = 0; i < maxDataLen; i++) {
      for (let b = 0; b < dataBlocks.length; b++) {
        if (i < dataBlocks[b].length) finalCw.push(dataBlocks[b][i]);
      }
    }
    for (let i = 0; i < ecPerBlock; i++) {
      for (let b = 0; b < ecBlocks.length; b++) {
        finalCw.push(ecBlocks[b][i]);
      }
    }
    return finalCw;
  }

  function createMatrix(size) {
    const modules = Array.from({ length: size }, () => new Uint8Array(size));
    const isFunc = Array.from({ length: size }, () => new Uint8Array(size));
    return { size, modules, isFunc };
  }

  function setFunc(m, r, c, dark) {
    if (r < 0 || c < 0 || r >= m.size || c >= m.size) return;
    m.modules[r][c] = dark ? 1 : 0;
    m.isFunc[r][c] = 1;
  }

  function drawFinder(m, row, col) {
    for (let dr = -1; dr <= 7; dr++) {
      for (let dc = -1; dc <= 7; dc++) {
        const r = row + dr;
        const c = col + dc;
        if (r < 0 || c < 0 || r >= m.size || c >= m.size) continue;
        const inOuter = dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6;
        const onBorder = dr === 0 || dr === 6 || dc === 0 || dc === 6;
        const inInner = dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4;
        setFunc(m, r, c, inOuter && (onBorder || inInner));
      }
    }
  }

  function drawAlignment(m, row, col) {
    for (let dr = -2; dr <= 2; dr++) {
      for (let dc = -2; dc <= 2; dc++) {
        const dist = Math.max(Math.abs(dr), Math.abs(dc));
        setFunc(m, row + dr, col + dc, dist !== 1);
      }
    }
  }

  function drawFunctionPatterns(m, version) {
    const s = m.size;
    // Timing patterns
    for (let i = 0; i < s; i++) {
      setFunc(m, 6, i, i % 2 === 0);
      setFunc(m, i, 6, i % 2 === 0);
    }
    // Finder patterns
    drawFinder(m, 0, 0);
    drawFinder(m, 0, s - 7);
    drawFinder(m, s - 7, 0);

    // Alignment patterns
    const aligns = ALIGNMENT_PATTERNS[version] || [];
    for (let i = 0; i < aligns.length; i++) {
      for (let j = 0; j < aligns.length; j++) {
        const r = aligns[i];
        const c = aligns[j];
        const skipTopLeft = i === 0 && j === 0;
        const skipTopRight = i === 0 && j === aligns.length - 1;
        const skipBottomLeft = i === aligns.length - 1 && j === 0;
        if (!skipTopLeft && !skipTopRight && !skipBottomLeft) {
          drawAlignment(m, r, c);
        }
      }
    }

    // Reserve format info areas + dark module
    for (let i = 0; i <= 8; i++) {
      if (i !== 6) {
        setFunc(m, 8, i, false);
        setFunc(m, i, 8, false);
      }
    }
    for (let i = s - 8; i < s; i++) {
      setFunc(m, 8, i, false);
      setFunc(m, i, 8, false);
    }
    setFunc(m, s - 8, 8, true); // Dark module

    // Version info for >= 7
    if (version >= 7) {
      const vBits = VERSION_BITS[version];
      for (let i = 0; i < 18; i++) {
        const bit = ((vBits >>> i) & 1) === 1;
        const a = Math.floor(i / 3);
        const b = s - 11 + (i % 3);
        setFunc(m, a, b, bit);
        setFunc(m, b, a, bit);
      }
    }
  }

  function drawCodewords(m, codewords) {
    const s = m.size;
    let bitIdx = 0;
    const totalBits = codewords.length * 8;
    for (let right = s - 1; right >= 1; right -= 2) {
      if (right === 6) right = 5;
      const upward = ((right + 1) & 2) === 0;
      for (let vert = 0; vert < s; vert++) {
        const r = upward ? s - 1 - vert : vert;
        for (let j = 0; j < 2; j++) {
          const c = right - j;
          if (!m.isFunc[r][c]) {
            let bit = 0;
            if (bitIdx < totalBits) {
              bit = (codewords[bitIdx >>> 3] >>> (7 - (bitIdx & 7))) & 1;
              bitIdx++;
            }
            m.modules[r][c] = bit;
          }
        }
      }
    }
  }

  function maskBit(mask, r, c) {
    switch (mask) {
      case 0: return (r + c) % 2 === 0;
      case 1: return r % 2 === 0;
      case 2: return c % 3 === 0;
      case 3: return (r + c) % 3 === 0;
      case 4: return (Math.floor(r / 2) + Math.floor(c / 3)) % 2 === 0;
      case 5: return ((r * c) % 2 + (r * c) % 3) === 0;
      case 6: return (((r * c) % 2 + (r * c) % 3) % 2) === 0;
      case 7: return (((r + c) % 2 + (r * c) % 3) % 2) === 0;
      default: return false;
    }
  }

  function applyMaskAndFormat(base, mask) {
    const s = base.size;
    const grid = Array.from({ length: s }, (_, r) => {
      const row = new Uint8Array(s);
      for (let c = 0; c < s; c++) {
        let val = base.modules[r][c];
        if (!base.isFunc[r][c] && maskBit(mask, r, c)) {
          val ^= 1;
        }
        row[c] = val;
      }
      return row;
    });

    const fBits = FORMAT_BITS_M[mask];
    for (let i = 0; i <= 5; i++) grid[8][i] = (fBits >>> (14 - i)) & 1;
    grid[8][7] = (fBits >>> 8) & 1;
    grid[8][8] = (fBits >>> 7) & 1;
    grid[7][8] = (fBits >>> 6) & 1;
    for (let i = 0; i <= 5; i++) grid[5 - i][8] = (fBits >>> (5 - i)) & 1;

    for (let i = 0; i < 8; i++) grid[8][s - 1 - i] = (fBits >>> i) & 1;
    for (let i = 0; i < 7; i++) grid[s - 7 + i][8] = (fBits >>> (14 - i)) & 1;
    grid[s - 8][8] = 1;

    return grid;
  }

  function penaltyScore(grid) {
    const s = grid.length;
    let penalty = 0;
    // Regra 1: runs horizontais e verticais
    for (let r = 0; r < s; r++) {
      let runColor = grid[r][0], runLen = 1;
      for (let c = 1; c < s; c++) {
        if (grid[r][c] === runColor) {
          runLen++;
          if (runLen === 5) penalty += 3;
          else if (runLen > 5) penalty += 1;
        } else {
          runColor = grid[r][c];
          runLen = 1;
        }
      }
    }
    for (let c = 0; c < s; c++) {
      let runColor = grid[0][c], runLen = 1;
      for (let r = 1; r < s; r++) {
        if (grid[r][c] === runColor) {
          runLen++;
          if (runLen === 5) penalty += 3;
          else if (runLen > 5) penalty += 1;
        } else {
          runColor = grid[r][c];
          runLen = 1;
        }
      }
    }
    // Regra 2: blocos 2x2
    for (let r = 0; r < s - 1; r++) {
      for (let c = 0; c < s - 1; c++) {
        const v = grid[r][c];
        if (v === grid[r][c + 1] && v === grid[r + 1][c] && v === grid[r + 1][c + 1]) {
          penalty += 3;
        }
      }
    }
    // Regra 4: proporção escuro/claro
    let dark = 0;
    for (let r = 0; r < s; r++) {
      for (let c = 0; c < s; c++) if (grid[r][c]) dark++;
    }
    const pct = (dark * 100) / (s * s);
    penalty += Math.floor(Math.abs(pct - 50) / 5) * 10;
    return penalty;
  }

  function encode(text) {
    const bytes = toUtf8Bytes(String(text || ''));
    const version = selectVersion(bytes.length);
    const size = version * 4 + 17;
    const cw = buildCodewords(bytes, version);
    const m = createMatrix(size);
    drawFunctionPatterns(m, version);
    drawCodewords(m, cw);

    let bestGrid = null;
    let bestScore = Infinity;
    for (let mask = 0; mask < 8; mask++) {
      const candidate = applyMaskAndFormat(m, mask);
      const score = penaltyScore(candidate);
      if (score < bestScore) {
        bestScore = score;
        bestGrid = candidate;
      }
    }
    return { size, grid: bestGrid, version };
  }

  function toSVG(text, opts) {
    const options = opts || {};
    const pixelSize = options.size || 200;
    const quiet = options.quiet != null ? options.quiet : 3;
    const fg = options.fg || '#0f172a';
    const bg = options.bg || '#ffffff';

    const { size, grid } = encode(text);
    const total = size + quiet * 2;
    let paths = '';
    for (let r = 0; r < size; r++) {
      for (let c = 0; c < size; c++) {
        if (grid[r][c]) {
          paths += `M${c + quiet},${r + quiet}h1v1h-1z`;
        }
      }
    }
    return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${total} ${total}" width="${pixelSize}" height="${pixelSize}" shape-rendering="crispEdges" role="img" aria-label="QR Code da Comanda"><rect width="100%" height="100%" fill="${bg}"/><path d="${paths}" fill="${fg}"/></svg>`;
  }

  function renderToCanvas(canvas, text, opts) {
    const options = opts || {};
    const pixelSize = options.size || 200;
    const quiet = options.quiet != null ? options.quiet : 3;
    const fg = options.fg || '#0f172a';
    const bg = options.bg || '#ffffff';

    const { size, grid } = encode(text);
    const total = size + quiet * 2;
    const scale = Math.max(2, Math.floor(pixelSize / total));
    const dim = total * scale;

    canvas.width = dim;
    canvas.height = dim;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, dim, dim);
    ctx.fillStyle = fg;
    for (let r = 0; r < size; r++) {
      for (let c = 0; c < size; c++) {
        if (grid[r][c]) {
          ctx.fillRect((c + quiet) * scale, (r + quiet) * scale, scale, scale);
        }
      }
    }
  }

  global.PraiaQR = {
    encode,
    toSVG,
    renderToCanvas
  };
})(window);
