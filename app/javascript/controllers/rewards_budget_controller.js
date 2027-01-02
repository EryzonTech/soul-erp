import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["tiers", "template", "add", "share", "winnerShare", "total", "winnerTotal", "cashShare", "coinShare", "betterLuckShare", "coinField", "remaining", "remainingBetterLuck", "limitHint",
    "sampleBudget", "samplePopulation", "preview", "previewPanel", "manualPreview", "population", "singleModelSection", "selectedModel",
    "budgetField", "scheduleOption", "dateHint", "daily", "schedule", "weeks", "week", "weekTemplate", "dayTemplate", "copySelect", "day",
    "scheduleTotal", "budgetHint", "split", "splitEditor", "singleModeTab", "dailyModeTab", "splitModeLabel"]
  static values = { url: String, campaign: Boolean, locked: Boolean, agModels: Array }

  connect() {
    this.nextIndex = this.hasTiersTarget ? this.tiersTarget.children.length : 0
    if (this.hasManualPreviewTarget) this.manualPreviewTarget.hidden = true
    this.mainModel = this.hasSelectedModelTarget ? this.selectedModelTarget.value : ""
    this.activeSplitDay = "1"
    this.syncFields()
    const showSchedule = this.campaignValue && !this.lockedValue && this.dailyTarget.checked
    const showSample = this.hasSampleBudgetTarget && this.sampleBudgetTarget.value && this.samplePopulationTarget.value
    if (showSchedule || showSample) this.queuePreview()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.request?.abort()
  }

  changed({ target, type }) {
    if (this.lockedValue || !target.matches("[data-budget-input], [data-reward-options-item], [data-reward-options-select-all]")) return

    if (this.campaignValue) {
      if (target.matches("[data-allocation-input]")) {
        if (type === "input") return

        this.queuePreview()
        return
      }
      const cell = target.closest(".reward-schedule-day")
      if (cell && target.type === "number") {
        const fixed = cell.querySelector("input[data-fixed]")
        if (fixed) fixed.value = target.value
        delete target.dataset.pendingAmount
        target.dataset.edited = "true"
        return
      }
      if (cell && target.tagName === "SELECT") {
        const fixed = cell.querySelector("input[data-fixed]")
        const input = cell.querySelector("input[type=number]")
        if (target.selectedOptions[0]?.dataset.modelBudget && !fixed?.value) {
          input.value = ""
        }
      }
    }
    if (type === "change" && target.type === "number") return
    this.syncFields()
    this.queuePreview()
  }

  finishDay({ target }) {
    if (this.lockedValue || target.type !== "number") return

    if (!target.dataset.edited && target.value) {
      if (target.dataset.pendingAmount !== undefined) target.value = target.dataset.pendingAmount
      delete target.dataset.pendingAmount
      return
    }

    delete target.dataset.edited
    delete target.dataset.pendingAmount
    const cell = target.closest(".reward-schedule-day")
    const fixed = cell.querySelector("input[data-fixed]")
    if (fixed) fixed.value = target.value
    this.syncSchedule()
    this.queuePreview()
  }

  clearDay({ currentTarget }) {
    const cell = currentTarget.closest(".reward-schedule-day")
    const input = cell.querySelector("input[type=number]")
    const fixed = cell.querySelector("input[data-fixed]")
    input.value = ""
    if (fixed) fixed.value = ""
    delete input.dataset.pendingAmount
    input.dataset.edited = "true"
    currentTarget.hidden = true
    const resetBtn = cell.querySelector(".reward-day-reset")
    if (resetBtn) resetBtn.hidden = true
    cell.dataset.fixed = "false"
    const mode = cell.querySelector(".reward-day-mode")
    const select = cell.querySelector("select")
    if (mode && !this.lockedValue) {
      mode.textContent = select.selectedOptions[0]?.dataset.modelBudget ? "Auto" : (select.value ? "Manual" : "")
    }
    input.focus()
  }

  resetDay({ currentTarget }) {
    const cell = currentTarget.closest(".reward-schedule-day")
    const input = cell.querySelector("input[type=number]")
    const fixed = cell.querySelector("input[data-fixed]")
    if (fixed) fixed.value = ""
    input.value = ""
    delete input.dataset.edited
    delete input.dataset.pendingAmount
    this.syncSchedule()
    this.applyInstantAutoAmounts()
    this.refreshNow()
    input.focus()
  }

  assignAG() {
    if (this.lockedValue || !this.agModelsValue.length) return

    this.dayTargets.forEach((cell, index) => {
      if (cell.hidden) return

      const select = cell.querySelector("select")
      const modelId = String(this.agModelsValue[index % this.agModelsValue.length])
      if (select.value !== modelId) {
        select.value = modelId
        if (select.selectedOptions[0]?.dataset.modelBudget) {
          cell.querySelector("input[type=number]").value = ""
        }
      }
    })
    this.syncSchedule()
    this.queuePreview()
  }

  useRemaining() {
    const cash = Math.round(this.cashShareTarget.valueAsNumber * 100) || 0
    const betterLuck = this.hasBetterLuckShareTarget ? (Math.round(this.betterLuckShareTarget.valueAsNumber * 100) || 0) : 0
    const targetCoins = this.hasBetterLuckShareTarget ? Math.max(0, 10000 - cash - betterLuck) : Number(this.coinShareTarget.max) * 100
    this.coinShareTarget.value = String(targetCoins / 100)
    this.syncFields()
    this.queuePreview()
    if (!this.coinFieldTarget.hidden) this.coinFieldTarget.querySelector("input").focus()
  }

  useRemainingBetterLuck() {
    if (!this.hasBetterLuckShareTarget) return

    const cash = Math.round(this.cashShareTarget.valueAsNumber * 100) || 0
    const coins = Math.round(this.coinShareTarget.valueAsNumber * 100) || 0
    const remaining = Math.max(0, 10000 - cash - coins)
    this.betterLuckShareTarget.value = String(remaining / 100)
    this.syncFields()
    this.queuePreview()
    this.betterLuckShareTarget.focus()
  }

  syncParticipantSplit() {
    const cash = Math.round(this.cashShareTarget.valueAsNumber * 100) || 0
    const coins = Math.round(this.coinShareTarget.valueAsNumber * 100) || 0
    const betterLuck = this.hasBetterLuckShareTarget ? (Math.round(this.betterLuckShareTarget.valueAsNumber * 100) || 0) : 0
    const validCash = this.cashShareTarget.value !== "" && this.cashShareTarget.validity.valid
    const limit = validCash ? 10000 - cash : 10000
    const withCoins = coins > 0
    this.coinShareTarget.max = String(limit / 100)
    this.coinFieldTarget.hidden = !withCoins
    const amount = this.coinFieldTarget.querySelector("input")
    amount.disabled = !withCoins
    amount.required = withCoins
    const coinRemaining = this.hasBetterLuckShareTarget ? Math.max(0, 10000 - cash - betterLuck) : limit
    this.remainingTarget.hidden = !validCash || coins === coinRemaining || (this.hasBetterLuckShareTarget && cash + betterLuck > 10000) || (!this.hasBetterLuckShareTarget && limit === 0)
    this.remainingTarget.textContent = `Use remaining ${coinRemaining / 100}%`

    if (this.hasRemainingBetterLuckTarget) {
      const blRemaining = Math.max(0, 10000 - cash - coins)
      this.remainingBetterLuckTarget.hidden = !validCash || betterLuck === blRemaining || cash + coins > 10000
      this.remainingBetterLuckTarget.textContent = `Use remaining ${blRemaining / 100}%`
    }

    const total = cash + coins + betterLuck
    const invalidTotal = this.hasBetterLuckShareTarget ? total !== 10000 : coins > limit
    this.limitHintTarget.classList.toggle("text-danger", invalidTotal)
    if (!validCash) {
      this.limitHintTarget.textContent = "Enter a cash pool percentage to calculate the participant split."
    } else if (this.hasBetterLuckShareTarget) {
      const label = `${cash / 100}% cash pool · ${coins / 100}% coins · ${betterLuck / 100}% Better Luck = ${total / 100}%`
      this.limitHintTarget.textContent = total === 10000 ? label : `${label} (must total 100%)`
    } else if (coins > limit) {
      this.limitHintTarget.textContent = `Coin winners can be at most ${limit / 100}%. Cash and coins must fit within 100%.`
    } else {
      const unassigned = (limit - coins) / 100
      const rest = unassigned > 0 ? ` · ${unassigned}% go straight to Better Luck` : ""
      this.limitHintTarget.textContent = `${cash / 100}% cash pool · ${coins / 100}% coins${rest}`
    }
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

  selectSingleMode() {
    if (this.lockedValue || !this.dailyTarget.checked) return

    this.dailyTarget.checked = false
    this.syncFields()
    this.queuePreview()
  }

  selectDailyMode() {
    if (this.lockedValue || this.dailyTarget.checked) return

    this.dailyTarget.checked = true
    this.syncFields()
    this.queuePreview()
  }

  updateSplitModeLabel() {
    if (!this.hasSplitModeLabelTarget) return

    const modes = Array.from(
      this.element.querySelectorAll("[name='reward_campaign[budget_allocations][split_by][]']:checked"),
      input => input.value
    )
    const key = ["institute", "assignment", "section"].filter(m => modes.includes(m)).join("+")
    const labels = {
      "": "Global pool",
      "institute": "Per institute",
      "assignment": "Per assignment (flat)",
      "section": "Per section (flat)",
      "institute+assignment": "Institute → Assignment",
      "institute+section": "Institute → Section",
      "assignment+section": "Assignment → Section",
      "institute+assignment+section": "Institute → Assignment → Section"
    }
    this.splitModeLabelTarget.textContent = labels[key] || "Global pool"
  }

  syncFields() {
    if (this.campaignValue) {
      const daily = this.dailyTarget.checked
      const budgeted = !!this.selectedModelTarget.value
      this.scheduleOptionTarget.hidden = false
      this.dailyTarget.disabled = this.lockedValue

      if (this.hasSingleModeTabTarget) {
        this.singleModeTabTarget.setAttribute("aria-selected", String(!daily))
        this.singleModeTabTarget.tabIndex = daily ? -1 : 0
      }
      if (this.hasDailyModeTabTarget) {
        this.dailyModeTabTarget.setAttribute("aria-selected", String(daily))
        this.dailyModeTabTarget.tabIndex = daily ? 0 : -1
      }

      this.selectedModelTarget.disabled = this.lockedValue || daily
      if (this.hasSingleModelSectionTarget) {
        this.singleModelSectionTarget.hidden = daily
      }

      const amount = this.selectedModelTarget.selectedOptions[0]?.dataset.modelBudget
      const budget = this.budgetFieldTarget.querySelector("input")
      if (amount && !this.lockedValue && !daily) budget.value = amount
      else if (!this.lockedValue && budget.readOnly) budget.value = ""
      budget.readOnly = !!amount
      this.budgetHintTarget.textContent = amount ? "Set by the selected model." : "This version has no saved model budget."
      this.budgetFieldTarget.hidden = daily || !budgeted
      budget.disabled = this.lockedValue || !budgeted || daily

      this.scheduleTarget.hidden = !daily
      this.scheduleTarget.disabled = this.lockedValue || !daily
      if (daily) this.syncSchedule()
      if (this.hasSplitEditorTarget) {
        const hasEditor = this.splitEditorTarget.innerHTML.trim() !== ""
        const hideEditor = this.lockedValue || !daily || !hasEditor
        this.splitEditorTarget.hidden = hideEditor
        this.splitEditorTarget.disabled = hideEditor
      }
      this.previewPanelTarget.hidden = !(daily || budgeted)
      this.updateSplitModeLabel()
      return
    }

    this.syncParticipantSplit()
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
    if (this.hasWinnerTotalTarget) {
      const cashBp = Math.round((this.cashShareTarget.valueAsNumber || 0) * 100)
      const winnerBp = this.winnerShareTargets.reduce((sum, input) => sum + Math.round((input.valueAsNumber || 0) * 100), 0)
      this.winnerTotalTarget.textContent = `${winnerBp / 100}% / ${cashBp / 100}% winners assigned`
      this.winnerTotalTarget.dataset.complete = cashBp > 0 && winnerBp === cashBp
    }
  }

  ensureDays(duration) {
    if (!this.hasWeeksTarget || !this.hasWeekTemplateTarget || !this.hasDayTemplateTarget) return

    const needed = Math.min(duration, 366)
    while (this.dayTargets.length < needed) {
      const dayIndex = this.dayTargets.length
      const weekIndex = Math.floor(dayIndex / 7)
      if (!this.weekTargets[weekIndex]) {
        const weekHtml = this.weekTemplateTarget.innerHTML
          .replaceAll("WEEK_NUM", String(weekIndex))
          .replaceAll("WEEK_LABEL", String(weekIndex + 1))
        this.weeksTarget.insertAdjacentHTML("beforeend", weekHtml)
      }
      const dayHtml = this.dayTemplateTarget.innerHTML.replaceAll("DAY_NUM", String(dayIndex + 1))
      this.weekTargets[weekIndex].querySelector(".reward-schedule-grid").insertAdjacentHTML("beforeend", dayHtml)
    }
  }

  syncSchedule() {
    const start = this.element.querySelector("[name='reward_campaign[starts_on]'][type=date]").valueAsNumber
    const end = this.element.querySelector("[name='reward_campaign[ends_on]'][type=date]").valueAsNumber
    const dayMs = 86400000
    const duration = (end - start) / dayMs + 1
    const dated = duration > 0
    const format = new Intl.DateTimeFormat("en-GB", { weekday: "short", day: "numeric", month: "short", timeZone: "UTC" })
    let total = 0
    let missing = 0
    let hasAuto = false

    if (dated && !this.lockedValue) this.ensureDays(duration)
    const visibleWeeks = dated ? Math.ceil(duration / 7) : 0

    this.dateHintTarget.hidden = dated
    this.scheduleTarget.querySelector('[data-week="all"]')?.toggleAttribute("hidden", !dated || duration <= 7)
    this.weekTargets.forEach((week, index) => { week.hidden = !dated || index * 7 >= duration })
    this.copySelectTargets.forEach(select => {
      const targetWeek = Number(select.dataset.targetWeek)
      select.innerHTML = '<option value="">Copy from…</option>'
      for (let w = 0; w < visibleWeeks; w += 1) {
        if (w === targetWeek) continue
        const opt = document.createElement("option")
        opt.value = String(w)
        opt.textContent = `Week ${w + 1}`
        select.append(opt)
      }
      select.hidden = visibleWeeks <= 1
    })
    this.dayTargets.forEach((cell, index) => {
      cell.hidden = !dated || index >= duration
      const input = cell.querySelector("input[type=number]")
      const select = cell.querySelector("select")
      const fixed = cell.querySelector("input[data-fixed]")
      if (!cell.hidden && !select.value && !this.lockedValue && this.agModelsValue.length > 0) {
        select.value = String(this.agModelsValue[index % this.agModelsValue.length])
      }
      const modelBudget = select.selectedOptions[0]?.dataset.modelBudget
      const isAuto = !!modelBudget
      if (isAuto) hasAuto = true
      if (isAuto && fixed?.disabled && !cell.hidden && !fixed.value && !this.lockedValue) {
        input.value = ""
      }
      input.disabled = select.disabled = cell.hidden
      if (fixed) {
        fixed.disabled = cell.hidden || !isAuto
        if (!isAuto) fixed.value = ""
      }
      const custom = isAuto && !!fixed?.value
      cell.dataset.fixed = String(custom)
      const resetBtn = cell.querySelector(".reward-day-reset")
      const clearBtn = cell.querySelector(".reward-day-clear")
      if (!this.lockedValue) {
        cell.querySelector(".reward-day-mode").textContent = custom ? "Fixed" : (isAuto ? "Auto" : (select.value ? "Manual" : ""))
      }
      if (resetBtn) resetBtn.hidden = this.lockedValue || !custom
      if (clearBtn) clearBtn.hidden = this.lockedValue || !input.value
      if (cell.hidden) return

      cell.querySelector("strong").textContent = Number.isFinite(start) ? format.format(start + index * dayMs) : `Day ${index + 1}`
      if (input.valueAsNumber > 0 && input.validity.valid) total += input.valueAsNumber
      else missing += 1
    })
    if (hasAuto) {
      this.scheduleTotalTarget.textContent = dated ? (this.splitTarget.dataset.total || "") : ""
      return
    }
    this.splitTarget.textContent = ""
    this.scheduleTotalTarget.textContent = dated ?
      `₹${total.toLocaleString("en-IN")} across ${duration} days${missing ? " · " + missing + " budgets missing" : ""}` :
      "Choose earning dates to calculate the total."
  }

  copyFromWeek({ currentTarget }) {
    const sourceWeek = Number(currentTarget.value)
    const targetWeek = Number(currentTarget.dataset.targetWeek)
    currentTarget.value = ""
    if (!Number.isInteger(sourceWeek) || !Number.isInteger(targetWeek) || sourceWeek === targetWeek) return

    const cells = this.dayTargets
    for (let offset = 0; offset < 7; offset += 1) {
      const source = cells[sourceWeek * 7 + offset]
      const target = cells[targetWeek * 7 + offset]
      if (!source || !target || target.hidden) continue

      for (const field of ["select", "input[data-fixed]", "input[type=number]"]) {
        const srcField = source.querySelector(field)
        const dstField = target.querySelector(field)
        if (srcField && dstField) dstField.value = srcField.value
      }
    }
    this.syncSchedule()
    this.queuePreview()
  }

  copyWeek({ currentTarget }) {
    const week = currentTarget.dataset.week
    const cells = this.dayTargets
    cells.forEach((cell, index) => {
      if (cell.hidden || index < 7 || (week !== "all" && Math.floor(index / 7) !== Number(week))) return

      const source = cells[week === "all" ? index % 7 : index - 7]
      for (const field of ["select", "input[data-fixed]", "input[type=number]"]) {
        const srcField = source.querySelector(field)
        const dstField = cell.querySelector(field)
        if (srcField && dstField) dstField.value = srcField.value
      }
    })
    this.syncSchedule()
    this.queuePreview()
  }

  applyInstantAutoAmounts() {
    const start = this.element.querySelector("[name='reward_campaign[starts_on]'][type=date]")?.valueAsNumber
    const end = this.element.querySelector("[name='reward_campaign[ends_on]'][type=date]")?.valueAsNumber
    const duration = (end - start) / 86400000 + 1
    if (!(duration > 0)) return

    const byModel = new Map()
    for (let day = 0; day < duration; day += 1) {
      const cell = this.dayTargets[day]
      if (!cell || cell.hidden) continue

      const select = cell.querySelector("select")
      const modelBudget = Number(select?.selectedOptions[0]?.dataset.modelBudget)
      if (!modelBudget) continue

      const modelId = select.value
      if (!byModel.has(modelId)) byModel.set(modelId, { budget: modelBudget, days: [] })
      const fixedVal = Number(cell.querySelector("input[data-fixed]")?.value) || 0
      byModel.get(modelId).days.push({ day, fixedVal })
    }

    byModel.forEach(({ budget, days }) => {
      const openDays = days.filter(d => !d.fixedVal)
      const fixedTotal = days.reduce((sum, d) => sum + d.fixedVal, 0)
      const remaining = budget - fixedTotal
      if (!openDays.length || remaining < openDays.length) return

      const base = Math.floor(remaining / openDays.length)
      const extra = remaining % openDays.length
      openDays.forEach((d, idx) => {
        const cell = this.dayTargets[d.day]
        const input = cell.querySelector("input[type=number]")
        input.value = String(base + (idx < extra ? 1 : 0))
        const clearBtn = cell.querySelector(".reward-day-clear")
        if (clearBtn && !this.lockedValue) clearBtn.hidden = false
      })
    })
  }

  selectSplitDay({ currentTarget }) {
    this.activeSplitDay = currentTarget.dataset.daySplitTab
    this.applyActiveSplitDay()
  }

  applyActiveSplitDay() {
    if (!this.hasSplitEditorTarget) return

    const tabs = Array.from(this.splitEditorTarget.querySelectorAll("[data-day-split-tab]"))
    if (!tabs.length) return

    const hasActive = tabs.some(tab => tab.dataset.daySplitTab === this.activeSplitDay)
    if (!hasActive) this.activeSplitDay = tabs[0].dataset.daySplitTab

    tabs.forEach(tab => {
      const selected = tab.dataset.daySplitTab === this.activeSplitDay
      tab.setAttribute("aria-selected", String(selected))
      tab.tabIndex = selected ? 0 : -1
    })
    this.splitEditorTarget.querySelectorAll("[data-day-split]").forEach(panel => {
      panel.hidden = panel.dataset.daySplit !== this.activeSplitDay
    })
  }

  resetDaySplit({ currentTarget }) {
    if (this.lockedValue) return

    const panel = currentTarget.closest("[data-day-split]")
    if (!panel) return

    panel.querySelectorAll("input[data-split-key]").forEach(input => {
      input.value = ""
    })
    this.refreshNow()
  }

  copyDaySplit({ currentTarget }) {
    if (this.lockedValue) return

    const scopeContainer = this.hasSplitEditorTarget ? this.splitEditorTarget : this.previewTarget
    const sourcePanel = currentTarget.closest("[data-day-split]")
    if (!sourcePanel) return

    const scope = currentTarget.dataset.copyScope
    const sourceModelId = sourcePanel.dataset.modelVersionId
    const fixedValues = new Map()
    sourcePanel.querySelectorAll("input[data-split-key]").forEach(input => {
      if (input.value !== "") fixedValues.set(input.dataset.splitKey, input.value)
    })

    scopeContainer.querySelectorAll("[data-day-split]").forEach(panel => {
      if (panel === sourcePanel) return
      if (scope === "same-model" && panel.dataset.modelVersionId !== sourceModelId) return

      panel.querySelectorAll("input[data-split-key]").forEach(input => {
        input.value = fixedValues.get(input.dataset.splitKey) || ""
      })
    })
    this.refreshNow()
  }

  refreshNow() {
    this.request?.abort()
    clearTimeout(this.timer)
    if (this.campaignValue && this.dailyTarget.checked && this.dateHintTarget.hidden) {
      this.scheduleTotalTarget.textContent = "Updating daily amounts…"
      this.splitTarget.setAttribute("aria-busy", "true")
    }
    this.previewTarget.setAttribute("aria-busy", "true")
    this.refresh()
  }

  queuePreview() {
    this.request?.abort()
    clearTimeout(this.timer)
    if (this.campaignValue && this.dailyTarget.checked && this.dateHintTarget.hidden) {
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
        const { population, html, amounts, total, split, split_editor } = await response.json()
        if (request.signal.aborted) return

        if (!this.scheduleTarget.hidden && this.dateHintTarget.hidden) {
          this.dayTargets.forEach((cell, index) => {
            if (cell.hidden) return
            const select = cell.querySelector("select")
            const input = cell.querySelector("input[type=number]")
            const fixed = cell.querySelector("input[data-fixed]")
            if (!select.selectedOptions[0]?.dataset.modelBudget || fixed?.value || input.dataset.edited) return

            const amount = amounts[index + 1] || ""
            if (input === document.activeElement) input.dataset.pendingAmount = amount
            else input.value = amount
            const clearBtn = cell.querySelector(".reward-day-clear")
            if (clearBtn && !this.lockedValue) clearBtn.hidden = !input.value
          })
          this.splitTarget.innerHTML = split
          this.scheduleTotalTarget.textContent = total ? `₹${BigInt(total).toLocaleString("en-IN")} total across all earning days` :
            "Enter daily budgets or assign models with saved budgets."
        }
        if (this.hasSplitEditorTarget) {
          const editorHtml = typeof split_editor === "string" ? split_editor : ""
          const hideEditor = this.lockedValue || !this.dailyTarget.checked || editorHtml.trim() === ""
          this.splitEditorTarget.innerHTML = editorHtml
          this.splitEditorTarget.hidden = hideEditor
          this.splitEditorTarget.disabled = hideEditor
          this.applyActiveSplitDay()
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

      if (this.campaignValue && this.dailyTarget.checked) this.scheduleTotalTarget.textContent = "Budget calculation unavailable. Change a value to retry."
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
