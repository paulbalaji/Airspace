// Leave the poster visible until playback starts. Low Power Mode can block autoplay.
const video = document.querySelector('#thames')
const toggle = document.querySelector('#toggle')
const motion = matchMedia('(prefers-reduced-motion: reduce)')
function updatePlayback() {
  toggle.setAttribute('aria-label', video.paused ? 'Play video' : 'Pause video')
  toggle.querySelector('use').setAttribute('href', video.paused ? '#play' : '#pause')
}
function play() {
  video.play().catch(updatePlayback)
}
toggle.hidden = false
toggle.addEventListener('click', () => video.paused ? play() : video.pause())
video.addEventListener('play', updatePlayback)
video.addEventListener('pause', updatePlayback)
motion.addEventListener('change', () => { if (motion.matches) video.pause() })
if (!motion.matches) play()

const list = document.querySelector('#city-list')
const cities = [...list.querySelectorAll('a')]
const screenLink = document.querySelector('#screen')
const screenshot = screenLink.querySelector('img')
const modal = document.querySelector('#enlarged')
const largeImage = modal.querySelector('img')
let index = 0

function chooseCity(next) {
  index = (next + cities.length) % cities.length
  const city = cities[index]
  for (const link of cities) {
    link.classList.toggle('selected', link === city)
    link.setAttribute('aria-pressed', link === city)
  }

  document.querySelector('#city-caption').textContent = city.textContent
  screenLink.setAttribute('aria-label', 'Enlarge ' + city.textContent + ' screenshot')
  screenLink.href = screenshot.src = city.href
  screenshot.alt = city.textContent + ' drone traffic and network charts in the native Airspace viewer'
  if (list.scrollWidth > list.clientWidth) {
    list.scrollLeft += city.getBoundingClientRect().left - list.getBoundingClientRect().left
  }
}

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
const metric = document.querySelector('#metric')
const chart = document.querySelector('#comparison')
const rows = policies.map(policy => {
  const row = document.createElement('div')
  row.className = 'row'
  row.innerHTML = '<span></span><div class="track"><div></div></div><output></output>'
  row.firstElementChild.textContent = policy.name
  chart.append(row)
  return row
})

function compare() {
  const key = metric.value
  const values = policies.map(policy => policy[key])
  const max = Math.max(...values)
  const best = key === 'seconds' || key === 'dropped' ? Math.min(...values) : max
  const formatter = new Intl.NumberFormat('en-GB', {
    minimumFractionDigits: key === 'seconds' || key === 'profit' ? 2 : 0,
  })
  rows.forEach((row, i) => {
    row.classList.toggle('best', values[i] === best)
    row.querySelector('.track div').style.width = 100 * values[i] / max + '%'
    row.querySelector('output').value = formatter.format(values[i])
  })
  document.querySelector('#summary').textContent = summary[key]
}
metric.parentElement.hidden = false
metric.addEventListener('change', compare)
compare()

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
