// Render the README overview on macOS with Node 20+, Helvetica Neue and ffmpeg.
// From the repository root, with @resvg/resvg-js 2.6.2 available to Node:
//   node docs/assets/render-alpha-overview.cjs
// The final six points remain on screen until the fade into the next loop.
const pathUtil = require('node:path')
const fs = require('node:fs'),
  { Resvg } = require('@resvg/resvg-js'),
  { execFileSync } = require('node:child_process')
const fps = 20,
  W = 1280,
  H = 736
const ink = '#f3f5ff',
  gold = '#ffe19c',
  grey = '#aebcf2'
const r = (x, y, w, h, c, rx = 0, a = 1, s = 'none', sw = 0) =>
  '<rect x="' +
  x +
  '" y="' +
  y +
  '" width="' +
  w +
  '" height="' +
  h +
  '" rx="' +
  rx +
  '" fill="' +
  c +
  '" opacity="' +
  a +
  '" stroke="' +
  s +
  '" stroke-width="' +
  sw +
  '"/>'
const text = (x, y, t, z, c = ink, b = 500, a = 'start') =>
  '<text x="' +
  x +
  '" y="' +
  y +
  '" font-family="Helvetica Neue" font-size="' +
  z +
  '" font-weight="' +
  b +
  '" fill="' +
  c +
  '" text-anchor="' +
  a +
  '">' +
  t +
  '</text>'
const path = (p, c, w = 0, s = 'none', op = 1) =>
  '<path d="' +
  p +
  '" fill="' +
  c +
  '" stroke="' +
  s +
  '" stroke-width="' +
  w +
  '" opacity="' +
  op +
  '" stroke-linejoin="round" stroke-linecap="round"/>'
const g = (a, t, body) => (a <= 0 ? '' : '<g transform="' + t + '" opacity="' + a + '">' + body + '</g>')
const tr = (x, y, scale = 1) => 'translate(' + x + ' ' + y + ') scale(' + scale + ')'
const mix = (x, y, k) => x + (y - x) * k
const blend = (a, b, k) => a.map((v, i) => mix(v, b[i], k))
function ease(x) {
  x = Math.max(0, Math.min(x, 1))
  return x * x * x * (x * (x * 6 - 15) + 10)
}
function range(t, x, y) {
  return ease((t - x) / (y - x))
}
const defs =
  '<defs><linearGradient id="bg" x2="1" y2="1"><stop stop-color="#15203a"/><stop offset="1" stop-color="#0d0f21"/></linearGradient><linearGradient id="screen" x2=".8" y2="1"><stop stop-color="#434f86"/><stop offset="1" stop-color="#212e52"/></linearGradient><linearGradient id="stand" x2="0" y2="1"><stop stop-color="#303d60"/><stop offset="1" stop-color="#65779a"/></linearGradient></defs>'
function panel([x, y, w, h], ws, id) {
  const k = w / 2
  let a = r(k - 43, h + 2, 86, 42, 'url(#stand)', 3) + r(k - 110, h + 41, 220, 8, '#8291b5', 4)
  a += r(-10, -10, w + 20, h + 20, '#070c19', 20, 1, '#64749d', 2.5) + r(0, 0, w, h, 'url(#screen)', 11)
  a +=
    '<clipPath id="screen' +
    id +
    '">' +
    r(0, 0, w, h, 'white', 11) +
    '</clipPath><g clip-path="url(#screen' +
    id +
    ')">'
  a += g(
    0.37,
    'scale(' + w / 100 + ' ' + h / 100 + ')',
    path('M0 77C23 70 33 100 68 67S94 40 100 41V100H0Z', '#414f89') +
      path('M0 52C24 75 37 95 71 82S91 64 100 60V100H0Z', '#1f2c54'),
  )
  a += r(0, 0, w, 29, '#1b2647') + text(15, 21, 'Workspace ' + ws, 18, '#d3dcf6', 600)
  for (let i = 0; i < 3; i++) a += r(w - 23 - i * 12, 12, 6, 6, i === 0 ? '#adbeee' : '#64769f', 3)
  return g(1, tr(x, y), a + '</g>')
}
function tile(box, id, alpha, sel) {
  const [x, y, w, h] = box
  if (alpha <= 0) return ''
  const c = ['#7677d4', '#da8938', '#229782'][id],
    light = ['#e9e9fc', '#fff0d9', '#d8f2ec'][id]
  const z = Math.min(w / 266, h / 302, 1.16),
    cw = w / z,
    ch = h / z,
    L = 21,
    b = cw - 2 * L
  let a = r(1, 6, w, h, '#0b1026', 11, 0.3)
  if (sel > 0) a += r(-3.5, -3.5, w + 7, h + 7, 'none', 13, sel, gold, 4.5)
  a += r(0, 0, w, h, '#f7f8fc', 10) + r(0, 0, w, 35 * z, '#dee4f2', 10) + r(0, 23 * z, w, 12 * z, '#dee4f2')
  let content = ''
  for (let i = 0; i < 3; i++) content += r(13 + i * 13, 14, 8, 8, ['#f77c72', '#f2bc56', '#66c281'][i], 4)
  content += text(cw / 2, 24, ['Draft', 'Notes', 'Research'][id], 18, '#2d3d59', 600, 'middle')
  let top = 35 + 0.065 * (ch - 35),
    dh = (ch - 35) * 0.86
  const row = (x, y, w, h = 6.25, col = '#c8d3e6') => r(x, y, w, h, col, h / 2)
  const rows = (y, ww, step) => ww.map((u, i) => row(L, top + dh * (y + i * step), b * u)).join('')
  content += row(L, top, b * [0.57, 0.42, 0.63][id], 11, c)
  if (id === 0) {
    content +=
      rows(0.135, [1, 0.88, 0.96, 0.66], 0.072) +
      r(L, top + 0.455 * dh, b, dh * 0.184, light, 6) +
      r(L, top + 0.455 * dh, 4, dh * 0.184, c, 2) +
      row(L + 14, top + 0.535 * dh, b * 0.67, 6, c) +
      rows(0.745, [0.95, 1, 0.58], 0.072)
  } else if (id === 1) {
    for (let j = 0; j < 5; j++) {
      let y = top + (0.147 + j * 0.175) * dh
      content += r(L, y, 18, 18, j < 2 ? c : light, 4, 1, c, 1.25)
      if (j < 2) content += path('M' + (L + 4) + ' ' + (y + 9) + 'l3.6 3.5 6.7 -7', 'none', 2.4, '#fff')
      content += row(L + 30, y + 5, (b - 30) * [0.88, 0.65, 1, 0.79, 0.66][j], 7.5)
    }
  } else {
    content += r(L, top + 0.135 * dh, b, 0.525 * dh, light, 8)
    let wide = (b - 20) / 7
    for (let j = 0; j < 7; j++) {
      let v = [0.136, 0.218, 0.18, 0.277, 0.246, 0.385, 0.419][j] * dh
      content += r(L + 10 + (j + 0.17) * wide, top + 0.612 * dh - v, wide * 0.66, v, c, 3, 0.94)
    }
    content += rows(0.755, [1, 0.92, 0.64], 0.077)
  }
  a += g(1, tr(0, 0, z), content)
  return g(alpha, tr(x, y), a)
}
const captions = [
  ['One window opens in the centre', '33% width'],
  ['Two sit side by side', '66% width'],
  ['Three fill the width', '100% width'],
  ['Focus Mode brings Research forward', ['Option', 'Return']],
  ['Return to the same three tiles', ['Option', 'Return']],
  ['Connect a second display', 'Two workspaces'],
  ['Move Research to the other screen', ['Option', 'Shift', 'L']],
  ['The other two windows recentre', '66% width'],
]
const beats = [0, 1.75, 3.55, 5.4, 7.55, 9.1, 10.95, 12.45]
function title(id, t, alpha) {
  let [headline, tag] = captions[id]
  let a = text(50, 91, headline, 39, ink, 700)
  if (Array.isArray(tag)) {
    let x = 1228
    const press = range(t, 0, 0.16) * (1 - range(t, 0.27, 0.6))
    for (const key of tag.slice().reverse()) {
      let w = key === 'L' ? 44 : key === 'Shift' ? 79 : 100
      x -= w
      a +=
        r(x, 51 + press * 3, w, 44, '#283657', 9, 1, '#8093c5', 1.5) + r(x, 51 + press * 3, w, 44, gold, 9, press)
      a += text(x + w / 2, 81 + press * 3, key, 22, press > 0.45 ? '#15203a' : ink, 600, 'middle')
      x -= 10
    }
  } else a += text(1228, 86, tag, 25, grey, 500, 'end')
  return g(alpha, '', a)
}
// Coordinates within a 16:9 panel. Scaling a whole panel preserves the
// monitor, window and bezel proportions throughout the camera movement.
const width = 944,
  height = 531,
  lengthSeconds = 27.8
const features = [
  ['Adaptive widescreen layouts', '#9baaff'],
  ['One-key Focus Mode', '#62c7b5'],
  ['Reliable multi-monitor focus and movement', '#ffc37a'],
  ['Automatic layout restoration', '#c7a5f8'],
  ['Built-in window borders', '#77c1ff'],
  ['Selected upstream fixes, available today', '#f59fa9'],
]
function bullets(t) {
  let s = ''
  for (const [i, [label, color]] of features.entries()) {
    const k = range(t, 14.36 + i * 0.58, 14.8 + i * 0.58)
    const x = i % 2 === 0 ? 43 : 671,
      y = 441 + Math.floor(i / 2) * 91
    const tick = r(0, -22, 26, 26, color, 13) + path('M6.7 -9.2l4.3 4.1 8.2 -8.7', 'none', 2.8, '#162139')
    s += g(k, tr(x, y + 11 * (1 - k)), tick + text(40, 0, label, 26, ink, 600))
  }
  return s
}
function draw(frame) {
  const t = frame / fps,
    end = range(t, lengthSeconds - 0.7, lengthSeconds - 0.07)
  const open1 = range(t, 0.12, 0.78),
    two = range(t, 1.85, 2.6),
    three = range(t, 3.65, 4.4)
  const focus = range(t, 5.57, 6.38) * (1 - range(t, 7.68, 8.38))
  const plug = range(t, 9.22, 10.28),
    move = range(t, 11.13, 12.06)
  const summary = range(t, 13.75, 14.65)
  let s =
    '<svg xmlns="http://www.w3.org/2000/svg" width="' +
    W +
    '" height="' +
    H +
    '" viewBox="0 0 ' +
    W +
    ' ' +
    H +
    '">' +
    defs +
    r(0, 0, W, H, 'url(#bg)', 24)
  s += r(52, 30, 12, 12, '#99aaff', 3) + text(75, 42, 'AEROSPACE ALPHA', 17, grey, 700)
  const i = beats.findLastIndex((x) => t >= x)
  const f = range(t, beats[i], beats[i] + 0.25)
  const cap =
    i === 0
      ? title(0, 0, 1)
      : title(i - 1, t - beats[i - 1], Math.max(0, 1 - f * 2)) + title(i, t - beats[i], Math.max(0, f * 2 - 1))
  s += g(1 - range(t, 13.73, 14.15), '', cap) + g(end, '', title(0, 0, 1))
  const screenW = mix(mix(width, 576, plug), 448, summary)
  const scale = screenW / width
  const gap = mix(40, 32, summary)
  const left = mix(mix((W - width) / 2, 44, plug), 176, summary)
  const top = mix(mix(132, 202, plug), 82, summary)
  const right = left + screenW + gap + 70 * (1 - plug)
  let desk = g(1, tr(left, top, scale), panel([0, 0, width, height], 1, 1))
  if (plug > 0) desk += g(range(plug, 0.46, 1), tr(right, top, scale), panel([0, 0, width, height], 2, 2))
  function grid(n, j) {
    const usable = width - 32,
      total = usable * [0, 0.33, 0.66, 1][n],
      tw = (total - (n - 1) * 14) / n
    return [(width - total) / 2 + j * (tw + 14), 42 + 0.05 * (height - 55), tw, (height - 55) * 0.9]
  }
  const center = grid(1, 0),
    spread = three * (1 - move)
  const A = blend(blend(center, grid(2, 0), two), grid(3, 0), spread)
  const B = blend(grid(2, 1), grid(3, 1), spread)
  // A lone tile uses a 50% width rule on the second 2560-point display.
  const dest = [(right - left) / scale + (width + 32) / 4, 42, (width - 32) / 2, height - 55]
  const C = blend(blend(grid(3, 2), center, focus), dest, move)
  C[1] -= Math.sin(Math.PI * move) * 30
  const appear = (q, u) => blend([q[0] + q[2] * 0.08, q[1] + q[3] * 0.16, q[2] * 0.84, q[3] * 0.84], q, u)
  let windows = tile(appear(A, open1), 0, open1, 1 - two)
  windows += tile(appear(B, two), 1, two, 1 - three)
  if (focus > 0) windows += r(0, 0, width, height, '#03071b', 11, 0.77 * focus)
  windows += tile(appear(C, three), 2, three, 1)
  desk += g(1, tr(left, top, scale), windows)
  desk += bullets(t)
  s += g(1 - end, '', desk)
  if (end > 0) s += g(end, tr(168, 132), panel([0, 0, width, height], 1, 1))
  return s + '</svg>'
}
const render = (svg) => new Resvg(svg, { font: { defaultFontFamily: 'Helvetica Neue' } }).render().asPng()
function renderOverview() {
  const dir = fs.mkdtempSync(require('node:os').tmpdir() + '/alpha-overview-')
  try {
    const memo = new Map()
    const name = pathUtil.join(__dirname, 'alpha-overview'),
      n = lengthSeconds * fps
    for (let f = 0; f < n; f++) {
      const svg = draw(f),
        file = dir + '/' + f + '.png'
      if (memo.has(svg)) fs.linkSync(memo.get(svg), file)
      else {
        fs.writeFileSync(file, render(svg))
        memo.set(svg, file)
      }
    }
    fs.copyFileSync(pathUtil.join(dir, String(19 * fps) + '.png'), name + '.png')
    const run = (args) =>
      execFileSync(
        'ffmpeg',
        ['-loglevel', 'error', '-y', '-framerate', String(fps), '-i', dir + '/%d.png', ...args],
        { stdio: 'inherit' },
      )
    run(['-pix_fmt', 'yuv420p', '-vcodec', 'libx264', '-crf', '15', '-movflags', '+faststart', name + '.mp4'])
    run([
      '-vf',
      'scale=960:552:flags=lanczos,format=rgb24,mpdecimate=hi=300:lo=150:frac=0.01,split[x][y];[x]palettegen=stats_mode=full[p];[y][p]paletteuse=dither=none:diff_mode=rectangle',
      '-fps_mode',
      'vfr',
      '-loop',
      '0',
      '-final_delay',
      '10',
      name + '.gif',
    ])
    console.log(name, memo.size, fs.statSync(name + '.gif').size)
  } finally {
    fs.rmSync(dir, { recursive: true })
  }
}
renderOverview()
