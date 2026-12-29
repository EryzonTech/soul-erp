import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["tiers", "template", "add", "share", "total", "coinShare", "coinField",
    "sampleBudget", "samplePopulation", "preview", "previewPanel", "manualPreview", "population", "selectedModel", "budgetField", "calendar",
    "scheduleOption", "daily", "schedule", "week", "day", "scheduleTotal", "budgetHint", "split"]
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
    if (!this.sampleBudgetTarget.value) this.sampleBudgetTarget.value = 1000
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
      this.scheduleOptionTarget.hidden = !budgeted
      this.dailyTarget.disabled = this.lockedValue || !budgeted
      const daily = budgeted && this.dailyTarget.checked
      const amount = this.selectedModelTarget.selectedOptions[0]?.dataset.modelBudget
      const budget = this.budgetFieldTarget.querySelector("input")
      if (amount) budget.value = amount
      else if (budget.readOnly) budget.value = ""
      budget.readOnly = !!amount
      this.budgetHintTarget.textContent = amount ? "Set by the selected model." : "This version has no saved model budget."
      this.scheduleTarget.hidden = !daily
      this.scheduleTarget.disabled = this.lockedValue || !daily
      if (daily) this.syncSchedule()
      this.budgetFieldTarget.hidden = !budgeted || daily
      this.budgetFieldTarget.querySelector("input").disabled = this.lockedValue || !budgeted || daily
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

  syncSchedule() {
    const start = this.element.querySelector("[name='reward_campaign[starts_on]'][type=date]").valueAsNumber
    const end = this.element.querySelector("[name='reward_campaign[ends_on]'][type=date]").valueAsNumber
    const dayMs = 86400000
    const duration = (end - start) / dayMs + 1
    const dated = duration > 0
    const format = new Intl.DateTimeFormat("en-GB", { weekday: "short", day: "numeric", month: "short", timeZone: "UTC" })
    const automatic = !!this.selectedModelTarget.selectedOptions[0]?.dataset.modelBudget ||
      this.dayTargets.some((cell, index) => (!dated || index < duration) && cell.querySelector("select").selectedOptions[0]?.dataset.modelBudget)
    this.automatic = automatic
    let total = 0
    let missing = 0

    this.weekTargets.forEach((week, index) => { week.hidden = dated && index * 7 >= duration })
    this.dayTargets.forEach((cell, index) => {
      cell.hidden = dated && index >= duration
      const input = cell.querySelector("input")
      const select = cell.querySelector("select")
      if (input.readOnly && !automatic) input.value = ""
      input.readOnly = automatic
      input.disabled = select.disabled = cell.hidden
      if (cell.hidden) return

      cell.querySelector("strong").textContent = Number.isFinite(start) ? format.format(start + index * dayMs) : `Day ${index + 1}`
      const occurrences = dated ? Math.ceil((duration - index) / 28) : 1
      if (input.valueAsNumber > 0 && input.validity.valid) total += input.valueAsNumber * occurrences
      else missing += occurrences
    })
    if (automatic) {
      this.scheduleTotalTarget.textContent = this.splitTarget.dataset.total ||
        "Select earning dates to split each model budget."
      return
    }
    this.splitTarget.textContent = ""
    this.scheduleTotalTarget.textContent = dated ?
      `₹${total.toLocaleString("en-IN")} across ${duration} days${missing ? " · " + missing + " budgets missing" : ""}` :
      "Choose earning dates to calculate the total."
  }

  copyWeek({ currentTarget }) {
    const week = currentTarget.dataset.week
    const cells = this.dayTargets
    cells.forEach((cell, index) => {
      if (cell.hidden || index < 7 || (week !== "all" && Math.floor(index / 7) !== Number(week))) return

      const source = cells[week === "all" ? index % 7 : index - 7]
      for (const field of ["select", "input"]) cell.querySelector(field).value = source.querySelector(field).value
    })
    this.syncSchedule()
    this.queuePreview()
  }

  queuePreview() {
    this.request?.abort()
    clearTimeout(this.timer)
    if (this.campaignValue && this.dailyTarget.checked && this.automatic) {
      this.scheduleTotalTarget.textContent = "Calculating model budgets…"
      this.splitTarget.textContent = ""
      this.dayTargets.forEach(cell => { cell.querySelector("input").value = "" })
    }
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
        const { population, html, amounts, total, split } = await response.json()
        if (request.signal.aborted) return

        if (!this.scheduleTarget.hidden && this.automatic) {
          this.dayTargets.forEach((cell, index) => { cell.querySelector("input").value = amounts[index + 1] || "" })
          this.splitTarget.innerHTML = split
          this.scheduleTotalTarget.textContent = total ? `₹${BigInt(total).toLocaleString("en-IN")} total across all earning days` :
            "Check the dates and model budgets."
        }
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

      if (this.campaignValue && this.automatic) this.scheduleTotalTarget.textContent = "Budget calculation unavailable. Change a value to retry."
      this.previewTarget.textContent = "The preview could not load. Change a value to try again."
      if (this.hasManualPreviewTarget) this.manualPreviewTarget.hidden = false
    } finally {
      if (!request.signal.aborted) this.previewTarget.removeAttribute("aria-busy")
    }
  }
}
