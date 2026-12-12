import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["tiers", "template", "add", "share", "total", "coinShare", "coinField",
    "sampleBudget", "samplePopulation", "preview", "previewPanel", "manualPreview", "population", "selectedModel", "budgetField", "calendar"]
  static values = { url: String, campaign: Boolean, locked: Boolean }

  connect() {
    this.nextIndex = this.hasTiersTarget ? this.tiersTarget.children.length : 0
    if (this.hasManualPreviewTarget) this.manualPreviewTarget.hidden = true
    this.syncFields()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.request?.abort()
  }

  changed({ target }) {
    if (this.lockedValue || !target.matches("[data-budget-input], [data-reward-options-item], [data-reward-options-select-all]")) return

    this.syncFields()
    this.queuePreview()
  }

  loadExample() {
    this.sampleBudgetTarget.value = 1000
    this.samplePopulationTarget.value = 200
    this.queuePreview()
  }

  add() {
    const row = this.templateTarget.content.cloneNode(true)
    row.querySelectorAll("[name], [id], [for]").forEach(element => {
      for (const attribute of ["name", "id", "for"]) {
        const value = element.getAttribute(attribute)
        if (value) element.setAttribute(attribute, value.replace("NEW_ROW", String(this.nextIndex)))
      }
    })
    this.nextIndex += 1
    this.tiersTarget.append(row)
    this.syncFields()
    this.queuePreview()
    this.tiersTarget.lastElementChild.querySelector("input").focus()
  }

  remove({ currentTarget }) {
    const row = currentTarget.closest("[data-budget-tier]")
    const next = row.nextElementSibling || row.previousElementSibling
    row.remove()
    this.syncFields()
    this.queuePreview()
    const focusTarget = next?.querySelector("input") || this.addTarget
    focusTarget.focus()
  }

  moveUp({ currentTarget }) {
    const row = currentTarget.closest("[data-budget-tier]")
    if (!row.previousElementSibling) return

    this.tiersTarget.insertBefore(row, row.previousElementSibling)
    this.afterMove(row, currentTarget)
  }

  moveDown({ currentTarget }) {
    const row = currentTarget.closest("[data-budget-tier]")
    if (!row.nextElementSibling) return

    this.tiersTarget.insertBefore(row.nextElementSibling, row)
    this.afterMove(row, currentTarget)
  }

  afterMove(row, button) {
    this.syncFields()
    this.queuePreview()
    const focusTarget = button.disabled ? row.querySelector("input") : button
    focusTarget.focus()
  }

  syncFields() {
    if (this.campaignValue) {
      const budgeted = this.selectedModelTarget.selectedOptions[0]?.dataset.budgeted === "true"
      this.budgetFieldTarget.hidden = !budgeted
      this.budgetFieldTarget.querySelector("input").disabled = this.lockedValue || !budgeted
      this.previewPanelTarget.hidden = !budgeted
      this.calendarTarget.hidden = budgeted
      this.calendarTarget.disabled = budgeted
      return
    }

    const withCoins = this.coinShareTarget.valueAsNumber > 0
    this.coinFieldTarget.hidden = !withCoins
    this.coinFieldTarget.querySelector("input").disabled = !withCoins
    const rows = Array.from(this.tiersTarget.children)
    this.addTarget.disabled = rows.length >= 100
    rows.forEach((row, index) => {
      row.querySelector("[data-action='rewards-budget#moveUp']").disabled = index === 0
      row.querySelector("[data-action='rewards-budget#moveDown']").disabled = index === rows.length - 1
      row.querySelector("[data-action='rewards-budget#remove']").disabled = rows.length === 1
    })
    const basisPoints = this.shareTargets.reduce((sum, input) => sum + Math.round((input.valueAsNumber || 0) * 100), 0)
    this.totalTarget.textContent = `${basisPoints / 100}% of budget assigned`
    this.totalTarget.dataset.complete = basisPoints === 10000
  }

  queuePreview() {
    this.request?.abort()
    clearTimeout(this.timer)
    this.previewTarget.setAttribute("aria-busy", "true")
    this.timer = setTimeout(() => this.refresh(), 220)
  }

  async refresh() {
    const request = new AbortController()
    this.request = request
    const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content
    const body = new FormData(this.element)
    body.delete("_method")
    try {
      const response = await fetch(this.urlValue, {
        method: "POST",
        signal: request.signal,
        headers: { Accept: this.campaignValue ? "application/json" : "text/html", "X-CSRF-Token": csrfToken || "" },
        body
      })
      if (!response.ok) throw new Error("Preview request failed")
      if (this.campaignValue) {
        const { population, html } = await response.json()
        if (request.signal.aborted) return

        this.populationTarget.textContent = population.toLocaleString("en-IN")
        this.previewTarget.innerHTML = html
      } else {
        const html = await response.text()
        if (!request.signal.aborted) {
          this.previewTarget.innerHTML = html
          if (this.hasManualPreviewTarget) this.manualPreviewTarget.hidden = true
        }
      }
    } catch (error) {
      if (error.name === "AbortError") return

      this.previewTarget.textContent = "The preview could not load. Change a value to try again."
      if (this.hasManualPreviewTarget) this.manualPreviewTarget.hidden = false
    } finally {
      if (!request.signal.aborted) this.previewTarget.removeAttribute("aria-busy")
    }
  }
}
