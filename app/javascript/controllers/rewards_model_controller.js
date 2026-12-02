import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["rows", "template", "add", "probability", "total", "totalValue"]

  connect() {
    this.nextIndex = this.rowsTarget.children.length
    this.updateAddButton()
    this.updateTotal()
  }

  add() {
    if (this.addTarget.disabled) return
    const row = this.templateTarget.content.cloneNode(true)

    row.querySelectorAll("[name], [id], [for]").forEach(element => {
      for (const attribute of ["name", "id", "for"]) {
        const value = element.getAttribute(attribute)
        if (value) element.setAttribute(attribute, value.replace("NEW_ROW", String(this.nextIndex)))
      }
    })

    this.nextIndex += 1
    this.rowsTarget.append(row)
    this.updateAddButton()
    this.updateTotal()
    this.rowsTarget.lastElementChild.querySelector("input")?.focus()
  }

  remove({ currentTarget }) {
    const row = currentTarget.closest("[data-rewards-model-row]")
    const next = row.nextElementSibling || row.previousElementSibling
    row.remove()
    this.updateAddButton()
    this.updateTotal()
    const nextButton = next?.querySelector("[data-action='rewards-model#remove']") || this.addTarget
    nextButton.focus()
  }

  toggleAmounts({ currentTarget }) {
    const payable = ["money", "coins"].includes(currentTarget.value)
    currentTarget.closest("[data-rewards-model-row]").querySelectorAll("[data-reward-amount]").forEach(field => {
      field.hidden = !payable
      field.querySelector("input").disabled = !payable
    })
  }

  updateAddButton() {
    this.addTarget.disabled = this.rowsTarget.children.length >= 100
  }

  updateTotal() {
    const basisPoints = this.probabilityTargets.reduce((sum, input) => {
      const value = input.valueAsNumber
      return Number.isFinite(value) ? sum + Math.round(value * 100) : sum
    }, 0)
    this.totalValueTarget.textContent = `${basisPoints / 100}%`
    this.totalTarget.dataset.complete = basisPoints === 10000
  }
}
