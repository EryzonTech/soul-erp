import { Controller } from "@hotwired/stimulus"

// The editor stores only a blob reference and alt text. Generate a fresh,
// authorized image URL from the form's portal and source question on each edit.
function registerImage(Quill) {
  if (Quill.imports["formats/questionImage"]) return
  class QuestionImage extends Quill.import("blots/block/embed") {
    static blotName = "questionImage"
    static tagName = "IMG"
    static className = "question-image"

    static create({ id, alt }) {
      const node = super.create()
      node.dataset.imageId = id
      node.alt = alt
      return node
    }

    static value(node) {
      return { id: Number(node.dataset.imageId), alt: node.alt }
    }
  }
  Quill.register(QuestionImage)
}

export default class extends Controller {
  static values = { upload: String, preview: String, source: String }
  static targets = ["editor", "workspace", "fallback", "field", "preview", "toggle", "file", "panel", "detail", "prompt", "status"]

  async connect() {
    this.events = new AbortController()
    const signal = this.events.signal
    this.element.closest("form").addEventListener("submit", event => {
      if (this.busy || !this.panelTarget.hidden) {
        event.preventDefault()
        event.stopImmediatePropagation()
        this.error("Finish inserting the image or link, or cancel it before saving.")
      }
    }, { capture: true, signal })

    if (this.quill) return
    try {
      await import("quill")
      if (signal.aborted) return
      const Quill = window.Quill
      registerImage(Quill)
      this.quill = new Quill(this.editorTarget, {
        theme: "snow",
        placeholder: "Add instructions or paste a YouTube link…",
        formats: ["bold", "italic", "underline", "strike", "header", "list", "link", "questionImage"],
        modules: {
          toolbar: {
            container: [
              [{ header: [1, 2, 3, false] }],
              ["bold", "italic", "underline", "strike"],
              [{ list: "ordered" }, { list: "bullet" }],
              ["link", "image", "clean"], ["undo", "redo"]
            ],
            handlers: {
              image: () => this.choose(), link: () => this.link(),
              undo: () => this.quill.history.undo(), redo: () => this.quill.history.redo()
            }
          },
          uploader: { handler: (range, files) => this.prepareImage(files[0], range) },
          history: { userOnly: true }
        }
      })
      const toolbar = this.quill.getModule("toolbar").container
      for (const [name, title] of Object.entries({ bold: "Bold", italic: "Italic", underline: "Underline",
        strike: "Strikethrough", link: "Insert link or YouTube video", image: "Insert image",
        clean: "Clear formatting", undo: "Undo", redo: "Redo" })) {
        const button = toolbar.querySelector(".ql-" + name)
        button.title = title
        button.setAttribute("aria-label", title)
        if (name === "undo") button.textContent = "↶"
        if (name === "redo") button.textContent = "↷"
      }
      const root = this.quill.root
      root.setAttribute("aria-labelledby", "instruction-label")
      root.setAttribute("role", "textbox")
      root.setAttribute("aria-multiline", "true")
      root.addEventListener("paste", event => {
        const file = event.clipboardData.files[0]
        if (!file) return
        event.preventDefault()
        this.prepareImage(file, this.selection())
      }, { capture: true, signal })
      root.addEventListener("drop", event => {
        if (!event.dataTransfer.files.length) return
        event.preventDefault()
        event.stopImmediatePropagation()
        this.prepareImage(event.dataTransfer.files[0], this.selection())
      }, { capture: true, signal })
      this.quill.clipboard.addMatcher("IMG", () => new (Quill.import("delta"))())
      this.quill.setContents(JSON.parse(this.fieldTarget.value))
      this.quill.history.clear()
      this.quill.on("text-change", () => this.sync())
      this.sync()
      this.fieldTarget.disabled = false
      this.fallbackTarget.disabled = true
      this.fallbackTarget.hidden = true
      this.workspaceTarget.hidden = false
      this.toggleTarget.hidden = false
    } catch (error) {
      this.error("The editor could not load. Reload the page to try again.")
      console.error(error)
    }
  }

  disconnect() {
    this.events?.abort()
  }

  reset() {
    if (!this.quill) return
    this.quill.getModule("toolbar").container.remove()
    const editor = document.createElement("div")
    editor.dataset.instructionEditorTarget = "editor"
    this.editorTarget.replaceWith(editor)
    this.quill = null
    this.previewTarget.hidden = true
    this.previewTarget.replaceChildren()
    this.workspaceTarget.hidden = true
    this.toggleTarget.textContent = "Participant preview"
    this.toggleTarget.hidden = true
    this.panelTarget.hidden = true
    this.fieldTarget.disabled = true
    this.fallbackTarget.hidden = false
    this.fallbackTarget.disabled = false
  }

  sync() {
    this.fieldTarget.value = JSON.stringify(this.quill.getContents())
    for (const image of this.editorTarget.querySelectorAll("img.question-image:not([src])")) {
      const url = new URL(this.uploadValue + "/" + image.dataset.imageId, window.location.origin)
      if (this.sourceValue) url.searchParams.set("question_id", this.sourceValue)
      image.src = url.href
      image.addEventListener("error", () => this.error("Image unavailable. Remove it and upload it again."), { once: true })
    }
  }

  selection() {
    return this.quill.getSelection() || this.quill.selection.savedRange || { index: this.quill.getLength() - 1, length: 0 }
  }

  choose() {
    if (this.busy) return
    this.range = this.selection()
    this.fileTarget.value = ""
    this.fileTarget.click()
  }

  selectFile() {
    this.prepareImage(this.fileTarget.files[0], this.range)
  }

  prepareImage(file, range) {
    if (!file || this.busy) return
    if (!["image/jpeg", "image/png", "image/webp"].includes(file.type) || file.size > 5 * 1024 * 1024) {
      return this.error("Choose a JPEG, PNG or WebP image up to 5 MB.")
    }
    this.openPanel(file, range, "Describe the image for participants who use a screen reader")
  }

  link() {
    if (this.busy) return
    const range = this.selection()
    this.openPanel(null, range, "Website or YouTube URL")
    const selected = this.quill.getText(range.index, range.length)
    this.detailTarget.value = this.quill.getFormat(range).link || (/^https?:\/\//i.test(selected) ? selected : "")
  }

  openPanel(file, range, prompt) {
    this.range = range
    this.file = file
    this.statusTarget.textContent = ""
    this.promptTarget.textContent = prompt
    this.panelTarget.hidden = false
    this.detailTarget.value = ""
    this.detailTarget.focus()
    this.quill.disable()
  }

  cancel() {
    if (this.busy) return
    this.panelTarget.hidden = true
    this.statusTarget.textContent = ""
    this.file = null
    this.quill.enable()
    this.quill.setSelection(this.range)
  }

  async insert() {
    if (this.busy) return
    const value = this.detailTarget.value.trim()
    const { index, length } = this.range
    if (!this.file) {
      if (!/^https?:\/\/[^\s]+$/i.test(value) || !URL.canParse(value)) return this.error("Enter a full http:// or https:// URL.")
      this.cancel()
      if (length) this.quill.formatText(index, length, "link", value, "user")
      else this.quill.insertText(index, value, { link: value }, "user")
      this.quill.setSelection(index + (length || value.length), 0)
      this.quill.format("link", false)
      return
    }
    if (!value) return this.error("Enter an image description.")
    this.busy = true
    this.statusTarget.classList.remove("text-danger")
    this.statusTarget.textContent = "Uploading image…"
    try {
      const body = new FormData()
      body.append("file", this.file)
      const response = await this.post(this.uploadValue, body)
      const { id } = await response.json()
      this.quill.enable()
      this.quill.insertEmbed(index, "questionImage", { id, alt: value }, "user")
      this.range = { index: index + 1, length: 0 }
      this.busy = false
      this.cancel()
    } catch (error) {
      this.error(error.message)
    } finally {
      this.busy = false
    }
  }

  async preview() {
    if (this.busy) return
    if (!this.previewTarget.hidden) {
      this.previewTarget.replaceChildren()
      this.previewTarget.hidden = true
      this.workspaceTarget.hidden = false
      this.toggleTarget.textContent = "Participant preview"
      return
    }
    if (!this.panelTarget.hidden) return this.error("Finish inserting the image or link before previewing.")
    this.busy = true
    try {
      const body = new FormData()
      body.append("instructions_json", this.fieldTarget.value)
      body.append("question_id", this.sourceValue)
      const response = await this.post(this.previewValue, body)
      this.previewTarget.innerHTML = await response.text()
      this.previewTarget.hidden = false
      this.workspaceTarget.hidden = true
      this.toggleTarget.textContent = "Back to editor"
      this.statusTarget.textContent = ""
    } catch (error) {
      this.error(error.message)
    } finally {
      this.busy = false
    }
  }

  async post(url, body) {
    const response = await fetch(url, {
      method: "POST", body, signal: this.events.signal,
      headers: { "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || "", Accept: "text/html, application/json" }
    })
    if (!response.ok || response.redirected) {
      const data = await response.json().catch(() => ({}))
      throw new Error(data.error || "Request failed. Check your connection and try again.")
    }
    return response
  }

  error(message) {
    this.statusTarget.classList.add("text-danger")
    this.statusTarget.textContent = message
  }
}
