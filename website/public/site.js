// Leave the poster visible until playback starts. Low Power Mode can block autoplay.
const video = document.querySelector('#thames')
const toggle = document.querySelector('#toggle')
const motion = matchMedia('(prefers-reduced-motion: reduce)')
const seek = document.querySelector('#seek')
const videoElapsed = document.querySelector('#elapsed')
let resumeAfterSeek = false

function videoTime(seconds) {
  return Math.floor(seconds / 60) + ':' + String(Math.floor(seconds % 60)).padStart(2, '0')
}

function updatePosition() {
  if (seek.disabled) return
  const time = video.currentTime
  seek.value = time
  seek.style.setProperty('--played', 100 * time / video.duration + '%')
  seek.setAttribute('aria-valuetext', time.toFixed(1) + ' of ' + video.duration.toFixed(1) + ' seconds')
  const stamp = videoTime(seek.valueAsNumber)
  if (videoElapsed.textContent !== stamp) videoElapsed.textContent = stamp
}

function loadDuration() {
  if (!Number.isFinite(video.duration) || video.duration <= 0) return
  seek.max = video.duration
  seek.disabled = false
  document.querySelector('#duration').textContent = videoTime(Math.round(video.duration))
  updatePosition()
}

function updatePlayback() {
  toggle.setAttribute('aria-label', video.paused ? 'Play video' : 'Pause video')
  toggle.querySelector('use').setAttribute('href', video.paused ? '#play' : '#pause')
}

function play() {
  video.play().catch(updatePlayback)
}

// Keep a paused frame still after scrubbing and resume a playing clip on release.
seek.addEventListener('pointerdown', event => {
  if (!event.isPrimary || event.button !== 0) return
  resumeAfterSeek = !video.paused
  video.pause()
})
seek.addEventListener('input', () => {
  // A seek to the exact end of a looping clip wraps to zero in WebKit.
  video.currentTime = Math.min(seek.valueAsNumber, video.duration - 0.01)
  updatePosition()
})
function finishSeek() {
  if (resumeAfterSeek) play()
  resumeAfterSeek = false
}
window.addEventListener('pointerup', finishSeek)
window.addEventListener('pointercancel', finishSeek)

toggle.addEventListener('click', () => video.paused ? play() : video.pause())
video.addEventListener('play', updatePlayback)
video.addEventListener('pause', updatePlayback)
video.addEventListener('durationchange', loadDuration)
if (video.requestVideoFrameCallback) {
  video.requestVideoFrameCallback(function frame() {
    updatePosition()
    video.requestVideoFrameCallback(frame)
  })
} else {
  video.addEventListener('timeupdate', updatePosition)
}
motion.addEventListener('change', () => {
  if (motion.matches) {
    resumeAfterSeek = false
    video.pause()
  }
})
async function prepareVideo() {
  // The static host ignores Range. Chromium can seek within a local copy of the 1.5 MB clip.
  if (location.protocol !== 'file:') {
    try {
      const response = await fetch(video.src)
      if (response.ok) video.src = URL.createObjectURL(await response.blob())
    } catch {
      // Keep the original URL for direct playback if the download fails.
    }
  }
  video.preload = 'metadata'
  document.querySelector('.transport').hidden = false
  if (!motion.matches) play()
}
prepareVideo()

const list = document.querySelector('#city-list')
const cities = [...list.querySelectorAll('a')]
const screenLink = document.querySelector('#screen')
const cityStatus = document.querySelector('#city-status')
const modal = document.querySelector('#enlarged')
const largeImage = modal.querySelector('img')
let index = 0
let shown = 0
let request = 0

async function chooseCity(next, focus = false) {
  const ticket = ++request
  index = (next + cities.length) % cities.length
  const city = cities[index]
  if (focus) city.focus({ preventScroll: true })
  if (list.scrollWidth > list.clientWidth) {
    list.scrollLeft += city.getBoundingClientRect().left - list.getBoundingClientRect().left
  }

  const previous = screenLink.querySelector('img')
  cityStatus.textContent = ''
  if (index === shown && previous.naturalWidth) return

  // Keep the current city interactive until the latest choice is ready to paint.
  const image = new Image()
  image.src = city.href
  const loading = setTimeout(() => {
    if (ticket === request) cityStatus.textContent = 'Loading ' + city.textContent + '…'
  }, 400)
  try {
    await image.decode()
  } catch {
    if (ticket !== request) return
    index = shown
    cityStatus.textContent = 'Could not load ' + city.textContent + '. Try again.'
    return
  } finally {
    clearTimeout(loading)
  }
  if (ticket !== request) return
  cityStatus.textContent = ''
  shown = index
  for (const link of cities) {
    link.classList.toggle('selected', link === city)
    link.setAttribute('aria-pressed', link === city)
  }
  document.querySelector('#city-caption').textContent = city.textContent
  screenLink.setAttribute('aria-label', 'Enlarge ' + city.textContent + ' screenshot')
  screenLink.href = image.src
  image.alt = city.textContent + ' drone traffic and network charts in the native Airspace viewer'
  screenLink.querySelector('img + img')?.remove()
  screenLink.prepend(image)
  if (motion.matches || !previous.animate) return previous.remove()
  previous.alt = ''
  previous.animate({ opacity: [1, 0] }, { duration: 280, easing: 'ease-out', fill: 'forwards' }).onfinish = () => previous.remove()
}

document.querySelector('.atlas').addEventListener('keydown', event => {
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
  const focused = cities.indexOf(event.target)
  const inList = focused !== -1
  const current = inList ? focused : index
  const key = event.key
  if (key === 'ArrowLeft' || (inList && key === 'ArrowUp')) chooseCity(current - 1, inList)
  else if (key === 'ArrowRight' || (inList && key === 'ArrowDown')) chooseCity(current + 1, inList)
  else return
  event.preventDefault()
})

let touch
screenLink.addEventListener('touchstart', event => {
  touch = event.touches.length === 1 ? event.touches[0] : null
}, { passive: true })
screenLink.addEventListener('touchend', event => {
  if (!touch) return
  const dx = event.changedTouches[0].clientX - touch.clientX
  const dy = event.changedTouches[0].clientY - touch.clientY
  if (Math.abs(dx) < 48 || Math.abs(dx) < 2 * Math.abs(dy)) return
  event.preventDefault()
  chooseCity(index + (dx < 0 ? 1 : -1))
}, { passive: false })

cities.forEach((city, i) => {
  city.setAttribute('role', 'button')
  city.setAttribute('aria-pressed', i === 0)
  city.addEventListener('click', event => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    event.preventDefault()
    chooseCity(i)
  })
  city.addEventListener('keydown', event => {
    if (event.key === ' ') {
      event.preventDefault()
      chooseCity(i)
    }
  })
})
document.querySelector('.stepper').hidden = false
for (const button of document.querySelectorAll('[data-step]')) {
  button.addEventListener('click', () => chooseCity(index + Number(button.dataset.step)))
}
screenLink.addEventListener('click', event => {
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || !modal.showModal) return
  event.preventDefault()
  const screenshot = screenLink.querySelector('img')
  largeImage.src = screenshot.src
  largeImage.alt = screenshot.alt
  modal.showModal()
})
modal.querySelector('button').addEventListener('click', () => modal.close())
modal.addEventListener('click', event => { if (event.target === modal) modal.close() })

// Network rows at 1× demand in docs/comparison.csv, rounded to the displayed precision.
const policies = [
  { name: 'FCFS',  delivered: 1694, dropped: 212, profit: 4176.23, seconds: 596.95 },
  { name: 'SJF',   delivered: 1781, dropped: 128, profit: 4601.39, seconds: 265.01 },
  { name: 'LLV',   delivered: 1759, dropped: 149, profit: 4607.38, seconds: 484.45 },
  { name: 'Split', delivered: 1772, dropped: 138, profit: 4653.89, seconds: 345.51 },
  { name: 'Rate',  delivered: 1739, dropped: 169, profit: 4890.42, seconds: 209.78 },
  { name: 'HRRN',  delivered: 1695, dropped: 213, profit: 4182.27, seconds: 590.18 },
]
const summary = {
  dropped: 'Shortest job first (SJF) dropped 128 orders. Rate dropped 169.',
  delivered: 'SJF finished 87 more deliveries than first come, first served (FCFS). Queued and outbound orders remain open.',
  profit: 'Rate earned £289.03 more than SJF, despite completing 42 fewer deliveries.',
  seconds: 'Rate was fastest on average. Only completed orders count towards this time.',
}
const rules = {
  FCFS: 'First come, first served. Dispatch the oldest order.',
  SJF: 'Shortest job first. Dispatch the shortest estimated flight.',
  LLV: 'Least lost value. Weigh the cost of delaying other orders.',
  Split: 'Eight drones per campus use LLV and seven use SJF.',
  Rate: 'Prioritise the highest expected fee per second of flight.',
  HRRN: 'Highest response ratio next. Prioritise long waits relative to flight time.',
}
const picker = document.querySelector('.picker')
const metric = document.querySelector('#metric')
const menu = document.querySelector('#metrics')
const options = [...menu.children]
const chart = document.querySelector('#comparison')
const note = document.querySelector('#summary')
let selected = options[0]
let inspected = null

function explain() {
  const key = selected.dataset.key
  if (!inspected) {
    note.textContent = summary[key]
    return
  }
  const higher = key === 'delivered' || key === 'profit'
  const best = policies.reduce((a, b) => (higher ? a[key] >= b[key] : a[key] <= b[key]) ? a : b)
  const gap = Math.abs(inspected[key] - best[key])
  const delta = {
    delivered: gap + ' fewer deliveries',
    dropped: gap + ' more drops',
    profit: '£' + gap.toFixed(2) + ' less profit',
    seconds: gap.toFixed(2) + ' s slower',
  }
  note.textContent = rules[inspected.name] + ' ' + (gap ? delta[key] + ' than ' + best.name + '.' : 'Best on this metric.')
}

const rows = policies.map(policy => {
  const row = document.createElement('button')
  row.type = 'button'
  row.className = 'row'
  row.innerHTML = '<span></span><span class="track"><span></span></span><span class="value"></span>'
  row.firstElementChild.textContent = policy.name
  row.addEventListener('click', () => {
    inspected = inspected === policy ? null : policy
    rows.forEach((item, i) => item.setAttribute('aria-pressed', policies[i] === inspected))
    explain()
  })
  row.setAttribute('aria-pressed', 'false')
  chart.append(row)
  return row
})

function compare() {
  const key = selected.dataset.key
  const values = policies.map(policy => policy[key])
  const max = Math.max(...values)
  const best = key === 'seconds' || key === 'dropped' ? Math.min(...values) : max
  const formatter = new Intl.NumberFormat('en-GB', {
    minimumFractionDigits: key === 'seconds' || key === 'profit' ? 2 : 0,
  })
  chart.setAttribute('aria-label', selected.textContent)
  rows.forEach((row, i) => {
    const value = formatter.format(values[i])
    row.classList.toggle('best', values[i] === best)
    row.querySelector('.track span').style.transform = 'scaleX(' + values[i] / max + ')'
    row.querySelector('.value').textContent = value
    row.setAttribute('aria-label', policies[i].name + ', ' + value + ' ' + selected.textContent + (values[i] === best ? ', best' : ''))
  })
  explain()
}

function openPicker(option) {
  if (menu.hidden) {
    menu.hidden = false
    metric.setAttribute('aria-expanded', 'true')
    const rect = metric.getBoundingClientRect()
    const below = innerHeight - rect.bottom
    const above = below < menu.scrollHeight + 16 && rect.top > below
    menu.classList.toggle('above', above)
    menu.style.maxHeight = (above ? rect.top : below) - 16 + 'px'
  }
  option.focus({ preventScroll: true })
  if (menu.scrollHeight > menu.clientHeight) option.scrollIntoView({ block: 'nearest' })
}
function closePicker(restoreFocus) {
  menu.hidden = true
  metric.setAttribute('aria-expanded', 'false')
  if (restoreFocus) metric.focus({ preventScroll: true })
}
metric.addEventListener('click', () => menu.hidden ? openPicker(selected) : closePicker(true))
for (const option of options) {
  option.addEventListener('click', () => {
    selected.setAttribute('aria-selected', 'false')
    selected = option
    selected.setAttribute('aria-selected', 'true')
    document.querySelector('#metric-name').textContent = selected.textContent
    compare()
    closePicker(true)
  })
}
picker.addEventListener('keydown', event => {
  if (event.altKey || event.ctrlKey || event.metaKey) return
  const current = options.indexOf(event.target)
  let next
  switch (event.key) {
    case 'Tab':
    case 'Escape':
      if (!menu.hidden) closePicker(true)
      return
    case 'Home': next = options[0]; break
    case 'End': next = options.at(-1); break
    case 'ArrowUp': next = current < 0 ? selected : options.at(current - 1); break
    case 'ArrowDown': next = current < 0 ? selected : options[(current + 1) % options.length]; break
    default:
      if (!/^[a-z]$/i.test(event.key)) return
      next = options.concat(options).slice(current + 1).find(o => o.textContent[0].toLowerCase() === event.key.toLowerCase())
  }
  if (next) {
    event.preventDefault()
    openPicker(next)
  }
})
function dismissPicker(event) {
  if (!menu.hidden && !picker.contains(event.target)) closePicker(false)
}
document.addEventListener('pointerdown', dismissPicker)
document.addEventListener('focusin', dismissPicker)
picker.hidden = false
document.querySelector('#hint').hidden = false
compare()

// Illustrate the measured average. No simulation runs in the browser.
const clock = document.querySelector('.clock')
const startClock = clock.querySelector('button')
const runSeconds = 49.27
let elapsed = 0
let runningSince = null
let animation
function updateClock(now) {
  const seconds = Math.min(runSeconds, elapsed + (now - runningSince) / 1000)
  const fraction = seconds / runSeconds
  const time = Math.floor(86400 * fraction)
  document.querySelector('#sim-time').textContent = [Math.floor(time / 3600), Math.floor(time / 60) % 60, time % 60]
    .map(n => String(n).padStart(2, '0')).join(':')
  document.querySelector('#wall-time').textContent = seconds.toFixed(2) + ' / 49.27 s'
  clock.querySelector('.ticks div').style.transform = 'scaleX(' + fraction + ')'
  if (seconds < runSeconds) animation = requestAnimationFrame(updateClock)
  else stopClock(0)
}
function stopClock(seconds) {
  cancelAnimationFrame(animation)
  runningSince = null
  elapsed = seconds
  startClock.setAttribute('aria-label', 'Play time comparison')
  startClock.querySelector('use').setAttribute('href', '#play')
}
startClock.addEventListener('click', () => {
  const now = performance.now()
  if (runningSince !== null) return stopClock(elapsed + (now - runningSince) / 1000)
  runningSince = now
  startClock.setAttribute('aria-label', 'Pause time comparison')
  startClock.querySelector('use').setAttribute('href', '#pause')
  updateClock(now)
})
clock.hidden = false

// All comparisons branch from the same London recording at noon.
const minute = document.querySelector('#minute')
const cursor = document.querySelector('.cursor')
const modes = document.querySelector('#replays')
const forecast = document.querySelector('.forecast')
const table = forecast.querySelector('table')
const lines = [...forecast.querySelectorAll('polyline')]
const storms = lines.map((line, i) => ({
  name: table.rows[i + 1].cells[0].textContent,
  delivered: Array.from(line.points, p => -p.y),
}))
// --matrix 240 --drain-each, network deltas against FCFS in the same weather.
const dispatchResults = {
  calm: {
    policies: [
      {
        name: 'SJF',
        delivered: [0, 511, 632, 865, 1387, 2082, 2975, 4031, 4933, 5786, 6560],
        profit: [0, 1384.59, 1735.80, 2367.37, 3961.50, 5861.10, 8274.52, 11025.36, 13381.05, 15786.26, 17831.22],
      },
      {
        name: 'Rate',
        delivered: [0, 342, 431, 597, 923, 1321, 1870, 2540, 3024, 3553, 4035],
        profit: [0, 1897.98, 4955.47, 8008.92, 11826.13, 15873.22, 20495.81, 25390.83, 29595.52, 34190.90, 38362.73],
      },
    ],
    returns: [
      {
        name: 'SJF',
        delivered: [8, 115, 514, 1156, 2100, 3132, 4074, 4951, 5730, 6570],
        profit: [126.74, 450.15, 1513.08, 3431.60, 5938.23, 8633.73, 11185.59, 13582.04, 15683.27, 17919.27],
      },
      {
        name: 'Rate',
        delivered: [8, 101, 406, 759, 1326, 1947, 2517, 3031, 3553, 4004],
        profit: [3408.84, 6392.65, 9965.02, 14028.43, 18570.90, 23329.93, 27933.03, 32305.55, 36699.46, 40901.52],
      },
    ],
  },
  squall: {
    policies: [
      {
        name: 'SJF',
        delivered: [0, 517, 669, 828, 1175, 1767, 2725, 3791, 4819, 5731, 6566],
        profit: [0, 1423.28, 1890.38, 2363.23, 3480.33, 5157.10, 7727.36, 10639.80, 13267.12, 15738.63, 17821.96],
      },
      {
        name: 'Rate',
        delivered: [0, 355, 508, 571, 837, 1164, 1749, 2395, 3021, 3591, 4119],
        profit: [0, 1953.68, 5038.17, 7791.92, 11468.80, 15204.82, 19754.37, 24632.07, 29224.26, 33865.11, 38053.81],
      },
    ],
    returns: [
      {
        name: 'SJF',
        delivered: [8, 120, 432, 924, 1721, 2879, 3996, 4892, 5731, 6538],
        profit: [181.80, 464.47, 1402.42, 2876.91, 5039.81, 8156.57, 10999.71, 13500.21, 15623.56, 17666.48],
      },
      {
        name: 'Rate',
        delivered: [8, 115, 353, 660, 1088, 1837, 2536, 3062, 3646, 4092],
        profit: [3261.44, 6263.74, 9798.92, 13544.31, 17634.25, 22612.38, 27512.62, 31909.92, 36422.46, 40522.91],
      },
    ],
  },
  front: {
    policies: [
      {
        name: 'SJF',
        delivered: [0, 516, 632, 856, 1351, 2022, 2933, 3922, 4673, 5485, 6362],
        profit: [0, 1400.39, 1729.25, 2366.37, 3822.57, 5657.94, 8092.11, 10648.83, 12623.70, 14884.85, 17167.07],
      },
      {
        name: 'Rate',
        delivered: [0, 350, 435, 597, 911, 1301, 1867, 2480, 2890, 3388, 3917],
        profit: [0, 1921.81, 4893.80, 7978.07, 11765.61, 15801.25, 20283.27, 24927.13, 28910.67, 33286.54, 37534.23],
      },
    ],
    returns: [
      {
        name: 'SJF',
        delivered: [8, 117, 498, 1103, 2006, 3011, 3859, 4636, 5442, 6395],
        profit: [134.73, 476.49, 1472.46, 3253.90, 5548.04, 8294.10, 10542.30, 12615.93, 14796.00, 17350.11],
      },
      {
        name: 'Rate',
        delivered: [8, 103, 390, 751, 1281, 1872, 2378, 2846, 3367, 3918],
        profit: [3410.07, 6405.95, 9912.91, 13997.52, 18336.70, 22908.14, 27271.32, 31461.85, 35830.44, 40164.25],
      },
    ],
  },
}
const comparisons = new Map([
  ['weather', { caption: 'Deliveries vs calm', guide: 'compare-weather' }],
  ['policies', { caption: 'Deliveries vs FCFS', guide: 'compare-alternate-futures' }],
  ['returns', { caption: 'Final deliveries vs FCFS', guide: 'finish-outstanding-orders' }],
])
const money = new Intl.NumberFormat('en-GB', { style: 'currency', currency: 'GBP', signDisplay: 'exceptZero' })
const conditions = document.querySelector('#conditions')
let wind = 'calm'
let mode = 'weather'

function signedCount(n) {
  if (n === 0) return '0'
  return (n > 0 ? '+' : '−') + Math.abs(n).toLocaleString('en-GB')
}

function replaySeries() {
  return mode === 'weather' ? storms : dispatchResults[wind][mode]
}

function showMinute() {
  const series = replaySeries()
  const i = minute.valueAsNumber - minute.min
  const time = '12:' + minute.value.padStart(2, '0')
  document.querySelector('#noon').textContent = time
  cursor.style.left = 100 * i / (minute.max - minute.min) + '%'
  minute.style.setProperty('--played', cursor.style.left)
  const labels = [mode === 'returns' ? 'Order cutoff ' + time : time]
  if (mode !== 'weather') labels.push('Wind ' + wind)
  if (mode === 'returns') {
    const lead = dispatchResults[wind].policies[0].delivered[minute.valueAsNumber].toLocaleString('en-GB')
    document.querySelector('#cutoff').textContent = time
    document.querySelector('#lead').textContent = lead
    document.querySelector('#settled').textContent = series[0].delivered[i].toLocaleString('en-GB')
    labels.push('SJF led FCFS by ' + lead + ' deliveries at cutoff')
  }
  const view = forecast.querySelector('svg').viewBox.baseVal
  series.forEach(({ name, delivered, profit }, j) => {
    const count = delivered[i]
    cursor.children[j].style.top = 100 * (-count - view.y) / view.height + '%'
    const row = table.rows[j + 1]
    row.cells[1].textContent = signedCount(count)
    const gap = count ? Math.abs(count) + (count > 0 ? ' more' : ' fewer') + ' deliveries' : 'no delivery difference'
    labels.push(name + ', ' + gap + ' since noon')
    if (profit) {
      row.cells[2].textContent = money.format(profit[i])
      labels.push(row.cells[2].textContent + ' profit difference')
    } else {
      const last = i ? count - delivered[i - 1] : 0
      row.cells[2].textContent = i ? signedCount(last) : '—'
      if (i) labels.push(Math.abs(last) + (last > 0 ? ' more' : ' fewer') + ' in the last minute')
    }
  })
  minute.setAttribute('aria-valuetext', labels.join('. '))
}

function showReplay(next) {
  mode = next
  const { caption, guide } = comparisons.get(mode)
  const dispatch = mode !== 'weather'
  conditions.hidden = !dispatch
  const series = replaySeries()
  const final = mode === 'returns'
  for (const button of modes.children) {
    button.setAttribute('aria-pressed', button.value === mode)
    document.getElementById(button.value + '-note').hidden = button.value !== mode
  }
  minute.min = final ? 1 : 0
  const axis = forecast.querySelector('.plot .clock-label')
  axis.firstElementChild.textContent = final ? '12:01' : '12:00'
  axis.children[1].hidden = final
  forecast.querySelector('figcaption span').textContent = caption
  minute.setAttribute('aria-label', caption)
  table.setAttribute('aria-label', dispatch ? caption + ' and profit difference' : 'Delivery difference from calm weather')
  const headers = dispatch ? ['Policy', 'Delivered', 'Profit'] : ['Weather', 'Since noon', 'Last min']
  headers.forEach((text, i) => { table.rows[0].cells[i].textContent = text })
  const ticks = dispatch ? ['+7,000', '+3,500', '0'] : ['0', '−500', '−1,000']
  forecast.querySelectorAll('.scale span').forEach((span, i) => { span.textContent = ticks[i] })
  forecast.querySelector('svg').setAttribute('viewBox', dispatch ? '0 -7000 ' + (minute.max - minute.min) + ' 7000' : '0 0 10 1000')
  series.forEach(({ name, delivered }, j) => {
    table.rows[j + 1].cells[0].textContent = name
    lines[j].setAttribute('points', delivered.map((n, i) => i + ',' + -n).join(' '))
  })
  document.querySelector('#weather a').hash = guide
  showMinute()
}
const winds = conditions.querySelectorAll('button')
for (const button of winds) button.addEventListener('click', () => {
  wind = button.value
  for (const option of winds) option.setAttribute('aria-pressed', option === button)
  showReplay(mode)
})
for (const button of modes.children) button.addEventListener('click', () => showReplay(button.value))
minute.addEventListener('input', showMinute)
window.addEventListener('hashchange', () => {
  const next = location.hash.slice(1)
  if (comparisons.has(next)) showReplay(next)
})
const initialMode = location.hash.slice(1)
showReplay(comparisons.has(initialMode) ? initialMode : 'weather')
modes.hidden = minute.hidden = cursor.hidden = false

const copy = document.querySelector('#copy-commands')
const commands = document.querySelector('#commands')
const statusText = copy.querySelector('span')
let reset
copy.hidden = false
copy.addEventListener('click', async () => {
  try {
    await navigator.clipboard.writeText(commands.textContent)
    statusText.textContent = 'Copied'
  } catch {
    window.getSelection().selectAllChildren(commands)
    statusText.textContent = 'Press ⌘C to copy'
  }
  clearTimeout(reset)
  reset = setTimeout(() => { statusText.textContent = 'Copy commands' }, 2500)
})
