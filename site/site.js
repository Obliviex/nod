const still = matchMedia('(prefers-reduced-motion: reduce)').matches

// ---- blur-in text: headings word by word, everything else as one piece ----
for (const h of document.querySelectorAll('h1[data-blur], h2[data-blur]')) {
  const walk = document.createTreeWalker(h, NodeFilter.SHOW_TEXT)
  const texts = []
  while (walk.nextNode()) texts.push(walk.currentNode)
  for (const t of texts) {
    t.replaceWith(...t.data.split(/(\s+)/).filter(Boolean).map((word) => {
      if (!word.trim()) return ' '
      const span = document.createElement('span')
      span.className = 'w'
      span.textContent = word
      return span
    }))
  }
  h.querySelectorAll('.w').forEach((el, i) => el.style.setProperty('--i', i))
}
const seen = new IntersectionObserver((entries) => {
  for (const e of entries) {
    if (!e.isIntersecting) continue
    e.target.classList.add('in')
    seen.unobserve(e.target)
  }
}, { rootMargin: '0px 0px -12% 0px' })
document.querySelectorAll('[data-blur]').forEach((el) => seen.observe(el))

// ---- the face at the top looks at your mouse ----
const hello = document.querySelector('.hello')
const look = hello.querySelector('.look')
if (!still) addEventListener('pointermove', (e) => {
  const box = hello.getBoundingClientRect()
  const dx = e.clientX - (box.left + box.width / 2)
  const dy = e.clientY - (box.top + box.height / 2)
  const far = Math.max(1, Math.hypot(dx, dy))
  const way = Math.min(1, far / 260) * 10
  look.style.setProperty('--x', `${(dx / far) * way}px`)
  look.style.setProperty('--y', `${(dy / far) * way}px`)
}, { passive: true })

// ---- who is looking: the pill does what it does in the app ----
const screen = document.querySelector('.screen')
const words = screen.querySelector('.pill span')
const says = document.querySelector('.says')
const people = [...document.querySelectorAll('.who button')]
const ANSWERS = {
  you: { state: 'yes', pill: 'Hi, Sam', says: 'It knows your face, sees you blink, and types your password.', wait: 1500 },
  other: { state: 'no', pill: "Didn't recognize you", says: "Not a face it knows, so your Mac stays locked. They'd still need your password.", wait: 2400 },
  photo: { state: 'no', pill: 'Blink or turn your head', says: 'The face matches, but a photo never blinks or turns, so your Mac stays locked. A good video could still fool it.', wait: 2400 }
}
let round = 0
const pause = (ms) => new Promise((done) => setTimeout(done, ms))
async function play(who) {
  const mine = ++round
  const answer = ANSWERS[who]
  people.forEach((b) => b.setAttribute('aria-pressed', b.dataset.who === who))
  const steps = [['locked', 350], ['looking', answer.wait], [answer.state, 0]]
  for (const [state, ms] of still ? steps.slice(2) : steps) {
    if (state === answer.state) {
      words.textContent = answer.pill
      says.textContent = answer.says
    }
    screen.dataset.state = state
    await pause(ms)
    if (mine !== round) return
  }
}
people.forEach((b) => b.addEventListener('click', () => play(b.dataset.who)))
new IntersectionObserver(([entry], self) => {
  if (!entry.isIntersecting) return
  self.disconnect()
  if (!round) play('you')
}, { threshold: 0.6 }).observe(screen)
