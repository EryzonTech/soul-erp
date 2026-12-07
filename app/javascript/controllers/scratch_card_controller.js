import { Controller } from "@hotwired/stimulus"

const BRUSH_RADIUS = 28
const FOILS = {
  violet: ["#b196ff", "#fff3f9", "#f4b9ef", "#b2c8ff", "#291749"],
  coral: ["#ff8db7", "#fff0ea", "#ffc483", "#ffc4e4", "#562139"],
  teal: ["#73e7cf", "#efffee", "#b9efd7", "#9ddcff", "#143c35"]
}

export default class extends Controller {
  static targets = ["opener", "dialog", "title", "form", "canvas", "progress", "status", "underlay", "button", "closeButton", "result", "fleck"]
  static values = { openTicket: String, earnedCard: Object, returnFocus: String }

  initialize() {
    this.reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)")
    this.fleckIndex = 0
    this.lastFleckAt = -Infinity
  }

  openerTargetConnected(button) {
    if (!this.canScratch()) return

    button.type = "button"
    button.lastElementChild.textContent = "Scratch card"
  }

  connect() {
    if (this.hasEarnedCardValue && this.canScratch()) {
      const { id, title, action } = this.earnedCardValue
      this.openCard(title, action)
      this.dispatch("earned", { detail: { cardId: id } })
      return
    }
    if (!this.hasOpenTicketValue) return

    const opener = this.openerTargets.find(button => button.closest(".scratch-ticket").id === this.openTicketValue)
    if (opener?.type === "button") this.open({ currentTarget: opener })
  }

  openLatest(event) {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return

    const cardId = event.currentTarget.dataset.cardId
    const opener = this.openerTargets.find(button => button.closest(".scratch-ticket").dataset.cardId === cardId)
    if (opener?.type !== "button") return

    event.preventDefault()
    this.open({ currentTarget: opener }, { fromHero: true })
  }

  showEarningRules() {
    const rules = this.element.querySelector("#scratch-earning-rules")
    rules.open = true
    rules.querySelector("summary").focus({ preventScroll: true })
  }

  open(event, { fromHero = false } = {}) {
    const opener = event.currentTarget
    if (opener.type !== "button" || this.dialogTarget.open) return

    const ticket = opener.closest(".scratch-ticket")
    this.openerId = ticket.id
    this.fromHero = fromHero
    this.openCard(ticket.querySelector("h3").textContent, opener.form.action, ticket.dataset.tone)
  }

  canScratch() {
    if (typeof this.dialogTarget.showModal !== "function") return false

    this.foilContext ||= this.canvasTarget.getContext("2d")
    return Boolean(this.foilContext)
  }

  openCard(title, action, tone = "violet") {
    this.dialogTarget.dataset.tone = tone
    this.dialogTarget.classList.remove("has-stroke")
    this.titleTarget.textContent = title
    this.formTarget.action = action
    this.formTarget.hidden = false
    this.progressTarget.value = 0
    this.setSubmitting(false)
    this.paintFoil(tone)
    this.dialogTarget.showModal()
  }

  start(event) {
    if (this.submitting || this.pointerId != null || event.button !== 0) return

    this.dialogTarget.classList.add("has-stroke")
    this.canvasTarget.setPointerCapture(event.pointerId)
    this.pointerId = event.pointerId
    this.lastPoint = this.point(event, this.canvasTarget.getBoundingClientRect())
    this.foilContext.beginPath()
    this.foilContext.arc(...this.lastPoint, BRUSH_RADIUS, 0, Math.PI * 2)
    this.foilContext.fill()
    this.scheduleMeasurement()
  }

  scratch(event) {
    if (this.pointerId !== event.pointerId || this.submitting) return

    const bounds = this.canvasTarget.getBoundingClientRect()
    const samples = event.getCoalescedEvents?.()
    this.foilContext.beginPath()
    this.foilContext.moveTo(...this.lastPoint)
    for (const sample of samples?.length ? samples : [event]) {
      this.lastPoint = this.point(sample, bounds)
      this.foilContext.lineTo(...this.lastPoint)
    }
    this.foilContext.stroke()
    this.scheduleMeasurement()
  }

  stop(event) {
    if (this.pointerId === event.pointerId) this.pointerId = null
  }

  submit(event) {
    if (this.submitting) {
      event.preventDefault()
      return
    }

    this.stopDrawing()
    this.balancesBeforeReveal = Object.fromEntries(Array.from(this.element.querySelectorAll("[data-wallet-currency]"), balance =>
      [balance.dataset.walletCurrency, balance.dataset.balanceAmount]))
    this.setSubmitting(true, "Revealing your reward…")
  }

  finish(event) {
    if (!event.detail.success && this.dialogTarget.open) {
      this.setSubmitting(false, "Couldn’t reveal the card. Try again.")
    }
  }

  resultTargetConnected(result) {
    if (!this.dialogTarget.open) return

    this.setSubmitting(false)
    this.formTarget.hidden = true
    const fresh = result.hasAttribute("data-fresh-reveal")
    const currency = result.dataset.outcome
    if (fresh) {
      const wallet = this.element.querySelector(`[data-wallet-currency="${currency}"]`)
      const previousAmount = this.balancesBeforeReveal?.[currency]
      if (wallet && previousAmount !== undefined && wallet.dataset.balanceAmount !== previousAmount) this.walletToHighlight = wallet
    }
    result.focus()
  }

  close() {
    if (!this.submitting) this.dialogTarget.close()
  }

  cancel(event) {
    if (this.submitting) event.preventDefault()
  }

  closed() {
    if (this.dialogTarget.open) return

    this.stopDrawing()
    this.fleckTargets.forEach(fleck => fleck.getAnimations?.().forEach(animation => animation.cancel()))
    if (this.hasResultTarget) this.resultTarget.remove()
    this.walletToHighlight?.classList.add("is-updated")
    this.walletToHighlight = null
    this.dispatch("closed")
    if (this.hasReturnFocusValue) document.getElementById(this.returnFocusValue)?.focus({ preventScroll: true })
    if (!this.openerId) return

    const ticket = document.getElementById(this.openerId)
    const opener = ticket?.querySelector(".scratch-card-open") || ticket?.querySelector("h3")
    const focusTarget = (this.fromHero && this.element.querySelector(".scratch-hero-link")) || opener || this.element.querySelector("#reward-card-list")
    focusTarget?.focus({ preventScroll: true })
    this.openerId = null
  }

  disconnect() {
    this.stopDrawing()
  }

  point(event, bounds) {
    return [
      (event.clientX - bounds.left) * this.canvasTarget.width / bounds.width,
      (event.clientY - bounds.top) * this.canvasTarget.height / bounds.height
    ]
  }

  scheduleMeasurement() {
    this.measurementFrame ??= requestAnimationFrame(() => {
      this.measurementFrame = null
      const cleared = this.clearedPercentage()
      if (cleared > this.progressTarget.value) this.emitFleck()
      this.progressTarget.value = cleared
      if (cleared >= this.progressTarget.max) this.buttonTarget.click()
    })
  }

  emitFleck() {
    const now = performance.now()
    if (this.reducedMotion.matches || now - this.lastFleckAt < 50) return

    const flecks = this.fleckTargets
    const fleck = flecks[this.fleckIndex]
    if (!fleck?.animate) return

    const [x, y] = this.lastPoint
    fleck.style.left = `${100 * x / this.canvasTarget.width}%`
    fleck.style.top = `${100 * y / this.canvasTarget.height}%`
    const drift = this.fleckIndex % 2 === 0 ? -16 : 16
    fleck.getAnimations().forEach(animation => animation.cancel())
    fleck.animate([
      { opacity: 1, transform: "translate(-50%, -50%) rotate(45deg)" },
      { opacity: 0, transform: `translate(${drift}px, -22px) rotate(125deg) scale(.4)` }
    ], { duration: 300, easing: "ease-out" })
    this.lastFleckAt = now
    this.fleckIndex = (this.fleckIndex + 1) % flecks.length
  }

  clearedPercentage() {
    if (!this.mask) {
      const canvas = document.createElement("canvas")
      canvas.width = 56
      canvas.height = 42
      this.mask = canvas.getContext("2d", { willReadFrequently: true })
    }

    // Sample the foil's alpha on a small canvas. Repeated strokes over the same area add no progress.
    const { width, height } = this.mask.canvas
    this.mask.clearRect(0, 0, width, height)
    this.mask.drawImage(this.canvasTarget, 0, 0, width, height)
    const { data } = this.mask.getImageData(0, 0, width, height)
    let remaining = 0
    for (let i = 3; i < data.length; i += 4) remaining += data[i]
    return 100 * (1 - remaining / (width * height * 255))
  }

  stopDrawing() {
    if (this.measurementFrame != null) cancelAnimationFrame(this.measurementFrame)
    this.measurementFrame = null
    if (this.pointerId != null && this.canvasTarget.hasPointerCapture(this.pointerId)) {
      this.canvasTarget.releasePointerCapture(this.pointerId)
    }
    this.pointerId = null
  }

  setSubmitting(submitting, message = "") {
    this.submitting = submitting
    this.dialogTarget.classList.toggle("is-revealing", submitting)
    this.closeButtonTarget.disabled = submitting
    this.underlayTarget.lastElementChild.textContent = submitting ? "Revealing…" : "Reward hidden"
    this.statusTarget.textContent = message
  }

  paintFoil(tone) {
    const { width, height } = this.canvasTarget
    const context = this.foilContext
    const [shadow, shine, middle, edge, ink] = FOILS[tone] || FOILS.violet
    const gradient = context.createLinearGradient(0, height, width, 0)
    gradient.addColorStop(0, shadow)
    gradient.addColorStop(.32, shine)
    gradient.addColorStop(.61, middle)
    gradient.addColorStop(1, edge)
    context.globalCompositeOperation = "source-over"
    context.fillStyle = gradient
    context.fillRect(0, 0, width, height)

    context.strokeStyle = "rgba(255, 255, 255, 0.65)"
    context.lineWidth = 2
    context.setLineDash([8, 8])
    context.strokeRect(20, 20, width - 40, height - 40)
    context.setLineDash([])
    context.fillStyle = "rgba(255, 255, 255, 0.48)"
    for (let x = 39; x < width - 30; x += 25) {
      for (let y = 39; y < height - 30; y += 26) context.fillRect(x, y, 2, 2)
    }

    context.fillStyle = ink
    context.textAlign = "center"
    context.textBaseline = "middle"
    context.font = "700 37px system-ui, sans-serif"
    context.fillText("Scratch here", width / 2, height / 2)

    context.globalCompositeOperation = "destination-out"
    context.strokeStyle = "#000"
    context.fillStyle = "#000"
    context.lineJoin = "round"
    context.lineCap = "round"
    context.lineWidth = BRUSH_RADIUS * 2
  }
}
