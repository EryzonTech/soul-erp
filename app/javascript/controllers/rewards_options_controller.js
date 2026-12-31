import { Controller } from "@hotwired/stimulus"

const optionSelector = "[data-reward-options-item]"
const selectAllSelector = "[data-reward-options-select-all]"
const groupSelector = "[data-reward-options-group]"

export default class extends Controller {
  static targets = ["institutes", "assignments", "questions", "questionSearch", "questionType", "questionAssignment",
    "questionInstitute", "questionCategory", "questionRequired", "questionReset", "questionCount",
    "error", "trigger", "triggerChoice", "overlapWarning", "campaignStart", "campaignEnd", "summary", "assignmentStatus"]
  static values = { url: String, today: String, assignmentGroups: Array }

  connect() {
    this.syncTriggerChoices()
    for (const picker of [this.institutesTarget, this.assignmentsTarget, this.questionsTarget]) this.syncBulkSelections(picker)
    this.updateSummary()
    if (this.hasOverlapWarningTarget) this.overlapWarningTarget.focus()
  }

  disconnect() {
    this.request?.abort()
  }

  addTrigger() {
    const trigger = this.triggerTargets.find(fieldset => fieldset.dataset.key === this.triggerChoiceTarget.value)
    if (!trigger) return

    trigger.hidden = false
    trigger.disabled = false
    this.syncTriggerChoices()
    trigger.querySelector("select").focus()
  }

  removeTrigger({ currentTarget }) {
    const trigger = currentTarget.closest("fieldset")
    trigger.hidden = true
    trigger.disabled = true
    this.syncTriggerChoices()
    this.triggerChoiceTarget.focus()
    this.updateSummary()
  }

  syncTriggerChoices() {
    this.syncChoices(this.triggerChoiceTarget, this.triggerTargets.filter(trigger => !trigger.hidden))
  }

  syncChoices(choice, rows) {
    const usedKeys = new Set(rows.map(row => row.dataset.key))
    for (const option of choice.options) {
      option.disabled = usedKeys.has(option.value)
      option.hidden = option.disabled
    }
    choice.value = ""
    choice.disabled = !Array.from(choice.options).some(option => option.value && !option.disabled)
  }

  changePicker({ currentTarget: picker, target: input }) {
    if (input.matches(selectAllSelector)) {
      for (const option of this.bulkOptions(picker, input)) option.checked = input.checked
    } else if (!input.matches(optionSelector)) {
      return
    }

    this.syncBulkSelections(picker)
    if (picker === this.institutesTarget) {
      const previousAssignmentCount = this.selectedIds(this.assignmentsTarget).length
      const instituteIds = new Set(this.selectedIds(picker))
      const groups = this.assignmentGroupsValue.filter(group => instituteIds.has(String(group.id)))
      this.updateOptions(this.assignmentsTarget, groups, instituteIds.size ?
        "There are no assignments for these institutes." : "Choose an institute to see its assignments.")
      if (this.selectedIds(this.assignmentsTarget).length !== previousAssignmentCount) this.refreshQuestions()
    } else if (picker === this.assignmentsTarget) {
      this.refreshQuestions()
    }
  }

  filterQuestions() {
    this.questionsTarget.querySelector("[data-reward-options-list]").scrollTop = 0
    this.syncBulkSelections(this.questionsTarget)
  }

  resetQuestionFilters() {
    if (this.hasQuestionSearchTarget) this.questionSearchTarget.value = ""
    for (const target of ["questionType", "questionAssignment", "questionInstitute", "questionCategory", "questionRequired"]) {
      const prop = `has${target[0].toUpperCase()}${target.slice(1)}Target`
      if (this[prop]) this[`${target}Target`].value = ""
    }
    this.filterQuestions()
  }

  populateSelectOptions(select, items, defaultLabel) {
    const previous = select.value
    select.innerHTML = `<option value="">${defaultLabel}</option>`
    items.forEach(([value, label]) => {
      const option = document.createElement("option")
      option.value = String(value)
      option.textContent = label
      select.append(option)
    })
    select.value = items.some(([value]) => String(value) === previous) ? previous : ""
    select.disabled = items.length === 0
  }

  syncQuestionFilter() {
    const questions = Array.from(this.questionsTarget.querySelectorAll(optionSelector))
    const types = new Set(questions.map(input => input.dataset.questionType))
    const filter = this.questionTypeTarget
    filter.disabled = questions.length === 0
    if (!types.has(filter.value)) filter.value = ""
    for (const option of filter.options) {
      option.hidden = !!option.value && !types.has(option.value)
      option.disabled = option.hidden
    }

    if (this.hasQuestionAssignmentTarget) {
      const assignmentItems = Array.from(this.assignmentsTarget.querySelectorAll(`${optionSelector}:checked:not(:disabled)`),
        input => [input.value, input.closest("label").querySelector("span").textContent.trim()])
      this.populateSelectOptions(this.questionAssignmentTarget, assignmentItems, "All assignments")
    }
    if (this.hasQuestionInstituteTarget) {
      const instituteItems = Array.from(this.institutesTarget.querySelectorAll(`${optionSelector}:checked:not(:disabled)`),
        input => [input.value, input.closest("label").querySelector("span").textContent.trim()])
      this.populateSelectOptions(this.questionInstituteTarget, instituteItems, "All institutes")
    }
    if (this.hasQuestionCategoryTarget) {
      const categories = new Map()
      questions.forEach(input => {
        if (input.dataset.categoryId && input.dataset.categoryName) {
          categories.set(input.dataset.categoryId, input.dataset.categoryName)
        }
      })
      const categoryItems = Array.from(categories.entries()).sort((a, b) => a[1].localeCompare(b[1]))
      this.populateSelectOptions(this.questionCategoryTarget, categoryItems, "All categories")
    }

    const search = this.hasQuestionSearchTarget ? this.questionSearchTarget.value.trim().toLowerCase() : ""
    const assignmentVal = this.hasQuestionAssignmentTarget ? this.questionAssignmentTarget.value : ""
    const instituteVal = this.hasQuestionInstituteTarget ? this.questionInstituteTarget.value : ""
    const categoryVal = this.hasQuestionCategoryTarget ? this.questionCategoryTarget.value : ""
    const requiredVal = this.hasQuestionRequiredTarget ? this.questionRequiredTarget.value : ""

    for (const target of [this.questionSearchTarget, this.questionRequiredTarget]) {
      if (target) target.disabled = questions.length === 0
    }

    let shown = 0
    let selected = 0
    for (const input of questions) {
      const title = input.closest("label").textContent.toLowerCase()
      const assignmentIds = (input.dataset.assignmentIds || "").split(",")
      const match =
        (!search || title.includes(search)) &&
        (!filter.value || input.dataset.questionType === filter.value) &&
        (!assignmentVal || assignmentIds.includes(assignmentVal)) &&
        (!instituteVal || input.dataset.instituteId === instituteVal) &&
        (!categoryVal || input.dataset.categoryId === categoryVal) &&
        (!requiredVal || input.dataset.required === requiredVal)

      input.closest("label").hidden = !match
      if (match) shown++
      if (input.checked) selected++
    }
    const anyFilter = Boolean(search || filter.value || assignmentVal || instituteVal || categoryVal || requiredVal)
    if (this.hasQuestionResetTarget) this.questionResetTarget.hidden = !anyFilter
    this.questionCountTarget.textContent = questions.length ? `${shown} shown · ${selected} selected overall` : ""
    this.questionsTarget.querySelector(selectAllSelector).nextElementSibling.textContent =
      anyFilter ? "Select all matching questions" : "Select all questions"
  }

  syncBulkSelections(picker) {
    if (picker === this.questionsTarget) this.syncQuestionFilter()
    const assignments = picker === this.assignmentsTarget
    if (assignments) {
      const eligible = new Set(this.eligibleAssignmentOptions(picker))
      for (const option of picker.querySelectorAll(optionSelector)) {
        option.disabled = !eligible.has(option)
      }
    }
    const countBadge = picker.querySelector("[data-reward-options-selected-count]")
    if (countBadge) {
      const totalSelected = picker.querySelectorAll(`${optionSelector}:checked:not(:disabled)`).length
      countBadge.textContent = `(${totalSelected})`
    }
    for (const control of picker.querySelectorAll(selectAllSelector)) {
      const options = this.bulkOptions(picker, control)
      const selected = options.filter(option => option.checked).length
      control.disabled = options.length === 0
      control.checked = options.length > 0 && selected === options.length
      control.indeterminate = selected > 0 && !control.checked
      const group = control.closest(groupSelector)
      if (assignments && group) {
        const noMatches = options.length === 0
        control.nextElementSibling.textContent = noMatches ? "No matching assignments" : "Select all"
        const info = group.querySelector("[data-reward-no-match-info]")
        const tooltip = group.querySelector("[data-reward-no-match-tooltip]")
        if (info && tooltip) {
          info.hidden = !noMatches
          if (noMatches) {
            tooltip.textContent = this.groupNoMatchReason(group)
          }
        }
      }
    }
    if (assignments) this.updateAssignmentStatus()
  }

  updateAssignmentStatus() {
    const selectAll = this.assignmentsTarget.querySelector(selectAllSelector)
    this.assignmentStatusTarget.textContent = selectAll.disabled && this.assignmentsTarget.querySelector(optionSelector) ?
      "No assignments qualify for Select all with these dates." : ""
  }

  syncAssignmentBulk() {
    this.syncBulkSelections(this.assignmentsTarget)
  }

  eligibleAssignmentOptions(scope) {
    const options = Array.from(scope.querySelectorAll(optionSelector))
    const startsOn = this.campaignStartTarget.value
    const endsOn = this.campaignEndTarget.value
    if (startsOn && endsOn && endsOn < startsOn) return []

    const [, , cutoff] = [this.todayValue, startsOn, endsOn].sort()
    return options.filter(option => option.dataset.assignmentActive === "true" && option.dataset.endsOn >= cutoff &&
      (!endsOn || option.dataset.startsOn <= endsOn))
  }

  groupNoMatchReason(group) {
    const startsOn = this.campaignStartTarget.value
    const endsOn = this.campaignEndTarget.value
    if (startsOn && endsOn && endsOn < startsOn) {
      return "The campaign end date must be on or after the start date."
    }

    const options = Array.from(group.querySelectorAll(optionSelector))
    if (options.length === 0) return "No assignments found for this institute."

    const [, , cutoff] = [this.todayValue, startsOn, endsOn].sort()
    const cutoffLabel = cutoff === endsOn && endsOn ? `the campaign's last day (${cutoff})`
      : cutoff === startsOn && startsOn ? `the campaign's first day (${cutoff})`
      : `today (${cutoff})`
    const reasons = []
    if (options.some(o => o.dataset.assignmentActive !== "true")) {
      reasons.push("are inactive")
    }
    if (options.some(o => o.dataset.endsOn && o.dataset.endsOn < cutoff)) {
      reasons.push(`already ended before ${cutoffLabel}`)
    }
    if (endsOn && options.some(o => o.dataset.startsOn && o.dataset.startsOn > endsOn)) {
      reasons.push(`start after the campaign ends (${endsOn})`)
    }

    if (reasons.length === 0) {
      return "No assignments are active for the selected campaign dates."
    }
    return `You can only link active assignments that stay open through ${cutoffLabel}. These assignments ${reasons.join(" or ")}. Extend their end date or pick an active assignment.`
  }

  bulkOptions(picker, control) {
    const scope = control.closest(groupSelector) || picker
    if (picker === this.questionsTarget) {
      return Array.from(scope.querySelectorAll(optionSelector)).filter(option => !option.closest("label").hidden)
    }
    if (picker !== this.assignmentsTarget) return Array.from(scope.querySelectorAll(optionSelector))

    return this.eligibleAssignmentOptions(scope)
  }

  updateSummary() {
    const institutes = this.selectedNames(this.institutesTarget)
    const triggers = this.triggerTargets.filter(trigger => !trigger.disabled)
    this.summaryTarget.hidden = !institutes.length || !triggers.length
    if (this.summaryTarget.hidden) return

    const list = new Intl.ListFormat("en", { type: "disjunction" })
    const assignments = this.selectedNames(this.assignmentsTarget)
    const singleAssignment = assignments.length === 1 ? assignments[0] : null
    const time = this.element.querySelector("#reward-login-time").value
    const [hour, minute] = time.split(":")
    const loginTime = time && `${Number(hour) % 12 || 12}:${minute} ${Number(hour) >= 12 ? "PM" : "AM"}`
    const activities = {
      first_login: "sign in for the first time that day",
      timed_login: `sign in for the first time ${loginTime ? `at or after ${loginTime} IST` : "after the chosen time"}`,
      assignment_start: `start ${singleAssignment || "a linked assignment"}`,
      assignment_submit: `submit ${singleAssignment || "a linked assignment"}`,
      selected_question: `answer a selected question in ${singleAssignment || "a linked assignment"}`,
      attendance: "are marked present or late"
    }
    const instituteNames = institutes.length <= 2 ? new Intl.ListFormat("en").format(institutes) : `${institutes.length} selected institutes`
    const assignmentScoped = assignments.length > 0 && triggers.some(trigger => ["first_login", "timed_login", "attendance"].includes(trigger.dataset.key))
    const audience = `${instituteNames}${assignmentScoped ? " with a linked assignment" : ""}`
    const limits = { day: "per day", assignment: "per assignment", campaign: "during this campaign" }
    const limit = limits[triggers[0].querySelector("select").value]
    const reward = triggers.length === 1 ? `one card ${limit}` : "cards"
    const summary = `Participants at ${audience} can earn ${reward} when they ${list.format(triggers.map(trigger => activities[trigger.dataset.key]))}.`
    if (this.summaryTarget.textContent !== summary) this.summaryTarget.textContent = summary
  }

  selectedNames(picker) {
    return Array.from(picker.querySelectorAll(`${optionSelector}:checked:not(:disabled)`), option => option.closest("label").textContent.trim())
  }

  async refreshQuestions() {
    this.request?.abort()
    this.errorTarget.hidden = true
    const assignmentIds = this.selectedIds(this.assignmentsTarget)
    if (!assignmentIds.length) {
      this.questionsTarget.removeAttribute("aria-busy")
      this.updateOptions(this.questionsTarget, [], "Link an assignment to see its questions.")
      return
    }

    const request = new AbortController()
    this.request = request
    this.questionsTarget.setAttribute("aria-busy", "true")

    const instituteIds = this.selectedIds(this.institutesTarget)
    const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content

    try {
      const response = await fetch(this.urlValue, {
        method: "POST",
        signal: request.signal,
        headers: { Accept: "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrfToken || "" },
        body: JSON.stringify({ institute_ids: instituteIds, assignment_ids: assignmentIds, questions_only: true })
      })
      if (!response.ok) throw new Error("Unable to load reward questions")
      const { questions } = await response.json()
      if (request.signal.aborted) return

      this.updateOptions(this.questionsTarget, [{ options: questions }], "There are no questions for these assignments.")
    } catch {
      if (!request.signal.aborted) this.errorTarget.hidden = false
    } finally {
      if (!request.signal.aborted) this.questionsTarget.removeAttribute("aria-busy")
    }
  }

  selectedIds(picker) {
    return Array.from(picker.querySelectorAll(`${optionSelector}:checked:not(:disabled)`), input => input.value)
  }

  updateOptions(picker, groups, emptyMessage) {
    const selected = new Set(this.selectedIds(picker))
    const list = picker.querySelector("[data-reward-options-list]")
    const empty = picker.querySelector("[data-reward-options-empty]")
    const focused = list.contains(document.activeElement) ? document.activeElement : null
    const focusedGroup = focused?.matches(selectAllSelector) ? focused.closest(groupSelector)?.dataset.rewardOptionsGroup : null
    const itemTemplate = picker.querySelector("[data-reward-options-item-template]")
    const groupTemplate = picker.querySelector("[data-reward-options-group-template]")
    const scrollTop = list.scrollTop
    let restoreFocus
    const items = groups.flatMap(({ id, label, options }) => {
      const optionItems = options.map(([optionId, title, ...metadata]) => {
        const item = itemTemplate.content.firstElementChild.cloneNode(true)
        const input = item.querySelector(optionSelector)
        input.value = String(optionId)
        input.checked = selected.has(input.value)
        if (picker === this.questionsTarget) {
          const [qType, assignmentIds, instituteId, categoryId, categoryName, required] = metadata
          input.dataset.questionType = qType || ""
          if (assignmentIds) input.dataset.assignmentIds = assignmentIds
          if (instituteId) input.dataset.instituteId = instituteId
          if (categoryId) input.dataset.categoryId = categoryId
          if (categoryName) input.dataset.categoryName = categoryName
          if (required) input.dataset.required = required
        } else if (groupTemplate) {
          const [startsOn, endsOn, active] = metadata
          input.dataset.startsOn = startsOn
          input.dataset.endsOn = endsOn
          input.dataset.assignmentActive = active
        }
        if (focused?.matches(optionSelector) && focused.value === input.value) restoreFocus = input
        item.querySelector("span").textContent = title
        return item
      })
      if (!groupTemplate) return optionItems

      const group = groupTemplate.content.firstElementChild.cloneNode(true)
      group.dataset.rewardOptionsGroup = String(id)
      group.setAttribute("aria-label", label)
      group.querySelector("[data-reward-options-group-label]").textContent = label
      const selectAll = group.querySelector(selectAllSelector)
      selectAll.setAttribute("aria-label", `Select all assignments for ${label}`)
      if (group.dataset.rewardOptionsGroup === focusedGroup) restoreFocus = selectAll
      group.querySelector("[data-reward-options-group-items]").append(...optionItems)
      return group
    })
    empty.textContent = emptyMessage
    empty.hidden = items.length > 0
    list.replaceChildren(...items, empty)
    this.syncBulkSelections(picker)
    list.scrollTop = picker === this.questionsTarget ? 0 : scrollTop
    restoreFocus?.focus({ preventScroll: true })
  }
}
