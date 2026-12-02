import { Controller } from "@hotwired/stimulus"

const BRUSH_RADIUS = 28
const FOILS = {
  violet: ["#c591f6", "#f7e3ff", "#d9c1ff", "#aebdff", "#291749"],
  coral: ["#ff9dbf", "#ffe1eb", "#ffccad", "#ffc1d8", "#562139"],
  teal: ["#87eace", "#e4fff1", "#c7edff", "#93e1cb", "#143c35"]
}

export default class extends Controller {
  static targets = ["opener", "dialog", "title", "form", "canvas", "progress", "status", "underlay", "button", "closeButton", "result"]
  static values = { openTicket: String }

  openerTargetConnected(button) {
    if (typeof this.dialogTarget.showModal !== "function") return

    this.foilContext ||= this.canvasTarget.getContext("2d")
    if (!this.foilContext) return

    button.type = "button"
    button.lastElementChild.textContent = "Scratch card"
  }

  connect() {
    if (!this.hasOpenTicketValue) return

    const opener = this.openerTargets.find(button => button.closest(".scratch-ticket").id === this.openTicketValue)
    if (opener?.type === "button") this.open({ currentTarget: opener })
  }

  open(event) {
    const opener = event.currentTarget
    if (opener.type !== "button" || this.dialogTarget.open) return

    const ticket = opener.closest(".scratch-ticket")
    this.openerId = ticket.id
    this.dialogTarget.dataset.tone = ticket.dataset.tone
    this.titleTarget.textContent = ticket.querySelector("h3").textContent
    this.formTarget.action = opener.form.action
    this.formTarget.hidden = false
    this.progressTarget.value = 0
    this.setSubmitting(false)
    this.paintFoil(ticket.dataset.tone)
    this.dialogTarget.showModal()
  }

  start(event) {
    if (this.submitting || this.pointerId != null || event.button !== 0) return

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
    if (this.hasResultTarget) this.resultTarget.remove()
    this.dispatch("closed")
    if (!this.openerId) return

    const ticket = document.getElementById(this.openerId)
    const opener = ticket?.querySelector(".scratch-card-open") || ticket?.querySelector("h3")
    const focusTarget = opener || this.element.querySelector("#reward-card-list")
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
      this.progressTarget.value = cleared
      if (cleared >= this.progressTarget.max) this.buttonTarget.click()
    })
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
