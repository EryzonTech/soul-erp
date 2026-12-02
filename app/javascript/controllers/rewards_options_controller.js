import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["institutes", "assignments", "questions", "error"]
  static values = { url: String }

  connect() {
    this.element.querySelectorAll("[aria-controls^='reward-settings-']").forEach(toggle => this.syncTrigger(toggle))
  }

  disconnect() {
    this.request?.abort()
  }

  toggleTrigger({ currentTarget }) {
    this.syncTrigger(currentTarget)
  }

  syncTrigger(toggle) {
    const settings = document.getElementById(toggle.getAttribute("aria-controls"))
    settings.hidden = !toggle.checked
    settings.disabled = !toggle.checked
  }

  async refresh() {
    this.request?.abort()
    const request = new AbortController()
    this.request = request
    this.errorTarget.hidden = true
    this.assignmentsTarget.setAttribute("aria-busy", "true")
    this.questionsTarget.setAttribute("aria-busy", "true")

    const url = new URL(this.urlValue, window.location.origin)
    const instituteIds = this.selectedIds(this.institutesTarget)
    const assignmentIds = this.selectedIds(this.assignmentsTarget)
    instituteIds.forEach(id => url.searchParams.append("institute_ids[]", id))
    assignmentIds.forEach(id => url.searchParams.append("assignment_ids[]", id))

    try {
      const response = await fetch(url, { signal: request.signal, headers: { Accept: "application/json" } })
      if (!response.ok) throw new Error("Unable to load reward options")
      const { assignments, questions } = await response.json()
      if (request.signal.aborted) return

      this.updateOptions(this.assignmentsTarget, assignments, instituteIds.length ?
        "There are no assignments for these institutes." : "Choose an institute to see its assignments.")
      this.updateOptions(this.questionsTarget, questions, this.selectedIds(this.assignmentsTarget).length ?
        "There are no questions for these assignments." : "Link an assignment to see its questions.")
    } catch (error) {
      if (error.name !== "AbortError") this.errorTarget.hidden = false
    } finally {
      if (!request.signal.aborted) {
        this.assignmentsTarget.removeAttribute("aria-busy")
        this.questionsTarget.removeAttribute("aria-busy")
      }
    }
  }

  selectedIds(picker) {
    return Array.from(picker.querySelectorAll("input:checked"), input => input.value)
  }

  updateOptions(picker, options, emptyMessage) {
    const selected = new Set(this.selectedIds(picker))
    const list = picker.querySelector("[data-reward-options-list]")
    const empty = picker.querySelector("[data-reward-options-empty]")
    const template = picker.querySelector("template")
    const focusedValue = document.activeElement?.closest("fieldset") === picker ? document.activeElement.value : null
    const scrollTop = list.scrollTop
    let restoreFocus
    const items = options.map(([id, title]) => {
      const item = template.content.firstElementChild.cloneNode(true)
      const input = item.querySelector("input")
      input.value = String(id)
      input.checked = selected.has(input.value)
      if (input.value === focusedValue) restoreFocus = input
      item.querySelector("span").textContent = title
      return item
    })
    empty.textContent = emptyMessage
    empty.hidden = items.length > 0
    list.replaceChildren(...items, empty)
    list.scrollTop = scrollTop
    restoreFocus?.focus({ preventScroll: true })
  }
}
