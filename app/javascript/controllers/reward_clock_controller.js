import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["label", "value", "clock", "hour", "minute", "period"]

  connect() {
    const time = this.valueTarget.value
    if (time) {
      const [hour, minute] = time.split(":")
      this.hourTarget.value = String(Number(hour) % 12 || 12).padStart(2, "0")
      this.minuteTarget.value = minute
      this.setPeriod(Number(hour) >= 12 ? "PM" : "AM")
    }
    this.labelTarget.htmlFor = this.hourTarget.id
    this.valueTarget.hidden = true
    this.clockTarget.hidden = false
  }

  step({ currentTarget }) {
    const select = currentTarget.parentElement.querySelector("select")
    const delta = Number(currentTarget.dataset.step)
    const count = select.options.length - 1
    const index = select.selectedIndex - 1
    select.selectedIndex = index < 0 ? (delta > 0 ? 1 : count) : (index + delta + count) % count + 1
    this.update()
  }

  choosePeriod({ currentTarget }) {
    this.setPeriod(currentTarget.textContent)
    this.update()
  }

  setPeriod(period) {
    this.periodTargets.forEach(button => button.setAttribute("aria-pressed", String(button.textContent === period)))
  }

  update() {
    const hour = this.hourTarget.value
    const minute = this.minuteTarget.value
    const afternoon = this.periodTargets[1].getAttribute("aria-pressed") === "true"
    const hours = Number(hour) % 12 + (afternoon ? 12 : 0)
    this.valueTarget.value = hour && minute ? `${String(hours).padStart(2, "0")}:${minute}` : ""
    this.valueTarget.dispatchEvent(new Event("change", { bubbles: true }))
  }
}
