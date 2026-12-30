import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["tiers", "template", "add", "share", "total", "coinShare", "coinField",
    "sampleBudget", "samplePopulation", "preview", "previewPanel", "manualPreview", "population", "selectedModel", "budgetField",
    "scheduleOption", "dateHint", "manualHint", "autoHint", "daily", "schedule", "week", "day", "scheduleTotal", "budgetHint", "split"]
  static values = { url: String, campaign: Boolean, locked: Boolean }

  connect() {
    this.nextIndex = this.hasTiersTarget ? this.tiersTarget.children.length : 0
    if (this.hasManualPreviewTarget) this.manualPreviewTarget.hidden = true
    this.mainModel = this.hasSelectedModelTarget ? this.selectedModelTarget.value : ""
    this.syncFields()
    if (this.campaignValue && !this.lockedValue && this.dailyTarget.checked) this.queuePreview()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.request?.abort()
  }

  changed({ target, type }) {
    if (this.lockedValue || !target.matches("[data-budget-input], [data-reward-options-item], [data-reward-options-select-all]")) return

    if (this.campaignValue) {
      const cell = target.closest(".reward-schedule-day")
      if (cell && target.type === "number") {
        // Save the draft value for submission, but defer redistribution until focus leaves.
        cell.querySelector("input[data-fixed]").value = target.value
        delete target.dataset.pendingAmount
        target.dataset.edited = "true"
        return
      }
      if (target === this.selectedModelTarget) {
        this.dayTargets.forEach(day => {
          const select = day.querySelector("select")
          if (!select.value || select.value === this.mainModel) {
            select.value = target.value
          }
        })
        this.mainModel = target.value
      }
    }
    if (type === "change" && target.type === "number") return
    this.syncFields()
    this.queuePreview()
  }

  finishDay({ target }) {
    if (this.lockedValue || target.type !== "number") return

    if (!target.dataset.edited && target.value) {
      // A previous day's calculation may have finished while this field had focus.
      if (target.dataset.pendingAmount !== undefined) target.value = target.dataset.pendingAmount
      delete target.dataset.pendingAmount
      return
    }

    delete target.dataset.edited
    delete target.dataset.pendingAmount
    target.closest(".reward-schedule-day").querySelector("input[data-fixed]").value = target.value
    this.syncSchedule()
    this.queuePreview()
  }

  resetDay({ currentTarget }) {
    const day = currentTarget.closest(".reward-schedule-day")
    day.querySelector("input[data-fixed]").value = ""
    day.querySelector("input[type=number]").value = ""
    day.querySelector("select").focus()
    this.syncSchedule()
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
      const budgeted = !!this.selectedModelTarget.value
      this.scheduleOptionTarget.hidden = !budgeted
      this.dailyTarget.disabled = this.lockedValue || !budgeted
      const daily = budgeted && this.dailyTarget.checked
      const amount = this.selectedModelTarget.selectedOptions[0]?.dataset.modelBudget
      const budget = this.budgetFieldTarget.querySelector("input")
      if (amount && !this.lockedValue) budget.value = amount
      else if (!this.lockedValue && budget.readOnly) budget.value = ""
      budget.readOnly = !!amount
      this.budgetHintTarget.textContent = amount ? "Set by the selected model." : "This version has no saved model budget."
      this.scheduleTarget.hidden = !daily
      this.scheduleTarget.disabled = this.lockedValue || !daily
      if (daily) this.syncSchedule()
      this.budgetFieldTarget.hidden = !budgeted
      this.budgetFieldTarget.querySelector("input").disabled = this.lockedValue || !budgeted || daily
      this.previewPanelTarget.hidden = !budgeted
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
    this.automatic = !!this.selectedModelTarget.selectedOptions[0]?.dataset.modelBudget
    let total = 0
    let missing = 0

    if (!this.lockedValue) {
      this.manualHintTarget.hidden = this.automatic
      this.autoHintTarget.hidden = !this.automatic
    }
    this.dateHintTarget.hidden = dated
    this.scheduleTarget.querySelector('[data-week="all"]')?.toggleAttribute("hidden", !dated || duration <= 7)
    this.weekTargets.forEach((week, index) => { week.hidden = !dated || index * 7 >= duration })
    this.dayTargets.forEach((cell, index) => {
      cell.hidden = !dated || index >= duration
      const input = cell.querySelector("input[type=number]")
      const select = cell.querySelector("select")
      const fixed = cell.querySelector("input[data-fixed]")
      if (!select.value) select.value = this.selectedModelTarget.value
      if (this.automatic && fixed.disabled && !cell.hidden && !fixed.value && !this.lockedValue) {
        input.value = ""
      }
      input.disabled = select.disabled = cell.hidden
      fixed.disabled = cell.hidden || !this.automatic
      const custom = this.automatic && !!fixed.value
      cell.dataset.fixed = String(custom)
      if (!this.lockedValue) {
        cell.querySelector(".reward-day-mode").textContent = custom ? "Fixed" : (this.automatic ? "Auto" : "Manual")
      }
      cell.querySelector("button").hidden = this.lockedValue || !custom
      if (cell.hidden) return

      cell.querySelector("strong").textContent = Number.isFinite(start) ? format.format(start + index * dayMs) : `Day ${index + 1}`
      const occurrences = dated ? Math.ceil((duration - index) / 28) : 1
      if (input.valueAsNumber > 0 && input.validity.valid) total += input.valueAsNumber * occurrences
      else missing += occurrences
    })
    if (this.automatic) {
      this.scheduleTotalTarget.textContent = dated ? (this.splitTarget.dataset.total || "") : ""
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
      for (const field of ["select", "input[data-fixed]", "input[type=number]"]) {
        cell.querySelector(field).value = source.querySelector(field).value
      }
    })
    this.syncSchedule()
    this.queuePreview()
  }

  queuePreview() {
    this.request?.abort()
    clearTimeout(this.timer)
    if (this.campaignValue && this.dailyTarget.checked && this.automatic && this.dateHintTarget.hidden) {
      this.scheduleTotalTarget.textContent = "Updating daily amounts…"
      this.splitTarget.setAttribute("aria-busy", "true")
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

        if (!this.scheduleTarget.hidden && this.automatic && this.dateHintTarget.hidden) {
          this.dayTargets.forEach((cell, index) => {
            const input = cell.querySelector("input[type=number]")
            if (cell.querySelector("input[data-fixed]").value || input.dataset.edited) return

            const amount = amounts[index + 1] || ""
            if (input === document.activeElement) input.dataset.pendingAmount = amount
            else input.value = amount
          })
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
      if (!request.signal.aborted) {
        this.previewTarget.removeAttribute("aria-busy")
        if (this.hasSplitTarget) this.splitTarget.removeAttribute("aria-busy")
      }
    }
  }
}
