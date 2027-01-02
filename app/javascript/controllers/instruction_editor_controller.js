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

function registerAudio(Quill) {
  if (Quill.imports["formats/questionAudio"]) return
  class QuestionAudio extends Quill.import("blots/block/embed") {
    static blotName = "questionAudio"
    static tagName = "AUDIO"
    static className = "question-audio"

    static create({ id, title }) {
      const node = super.create()
      node.controls = true
      node.preload = "metadata"
      node.dataset.audioId = id
      node.dataset.audioTitle = title || ""
      return node
    }

    static value(node) {
      return { id: Number(node.dataset.audioId), title: node.dataset.audioTitle || "" }
    }
  }
  Quill.register(QuestionAudio)
}

export default class extends Controller {
  static values = { upload: String, audioUpload: String, preview: String, source: String }
  static targets = [
    "editor", "workspace", "fallback", "field", "preview", "toggle",
    "file", "audioFile", "panel", "detail", "prompt", "status",
    "recorder", "recordDot", "recordState", "recordTimer", "stopRecordBtn",
    "reRecordBtn", "insertRecordBtn", "recordPreview"
  ]

  async connect() {
    this.events = new AbortController()
    const signal = this.events.signal
    this.element.closest("form").addEventListener("submit", event => {
      if (this.busy || !this.panelTarget.hidden || !this.recorderTarget.hidden) {
        event.preventDefault()
        event.stopImmediatePropagation()
        this.error("Finish inserting the media or link, or cancel it before saving.")
      }
    }, { capture: true, signal })

    if (this.quill) return
    try {
      await import("quill")
      if (signal.aborted) return
      const Quill = window.Quill
      registerImage(Quill)
      registerAudio(Quill)
      this.quill = new Quill(this.editorTarget, {
        theme: "snow",
        placeholder: "Add instructions or paste a YouTube link…",
        formats: ["bold", "italic", "underline", "strike", "header", "list", "link", "questionImage", "questionAudio"],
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
    this.cleanupRecorder()
    this.events?.abort()
  }

  reset() {
    this.cleanupRecorder()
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
    this.recorderTarget.hidden = true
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
    for (const audio of this.editorTarget.querySelectorAll("audio.question-audio:not([src])")) {
      const url = new URL(this.audioUploadValue + "/" + audio.dataset.audioId, window.location.origin)
      if (this.sourceValue) url.searchParams.set("question_id", this.sourceValue)
      audio.src = url.href
      audio.addEventListener("error", () => this.error("Audio unavailable. Remove it and upload or record it again."), { once: true })
    }
  }

  selection() {
    return this.quill.getSelection() || this.quill.selection.savedRange || { index: this.quill.getLength() - 1, length: 0 }
  }

  choose() {
    if (this.busy || !this.recorderTarget.hidden) return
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
    if (this.busy || !this.recorderTarget.hidden) return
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
    if (!this.panelTarget.hidden || !this.recorderTarget.hidden) return this.error("Finish inserting the media or link before previewing.")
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

  chooseAudio() {
    if (this.busy || !this.panelTarget.hidden || !this.recorderTarget.hidden) return
    this.range = this.selection()
    this.audioFileTarget.value = ""
    this.audioFileTarget.click()
  }

  async selectAudioFile() {
    const file = this.audioFileTarget.files[0]
    if (!file || this.busy) return
    if (file.size < 1 || file.size > 15 * 1024 * 1024) {
      return this.error("Choose an audio clip up to 15 MB.")
    }
    await this.uploadAudioFile(file, file.name)
  }

  toggleRecord() {
    if (this.busy || !this.panelTarget.hidden) return
    if (!this.recorderTarget.hidden) return this.cancelRecording()
    this.range = this.selection()
    this.startRecording()
  }

  async startRecording() {
    if (this.busy) return
    if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) {
      return this.error("Audio recording is not supported in this browser. Try uploading an audio file instead.")
    }

    this.cleanupRecorder()
    this.statusTarget.textContent = ""
    try {
      this.mediaStream = await navigator.mediaDevices.getUserMedia({ audio: true })
    } catch {
      return this.error("Microphone access was denied. Allow microphone access and try again.")
    }

    const mimeType = [
      "audio/webm;codecs=opus",
      "audio/webm",
      "audio/mp4",
      "audio/ogg;codecs=opus",
      "audio/ogg"
    ].find(type => MediaRecorder.isTypeSupported(type)) || ""

    this.recordedChunks = []
    this.recordedBlob = null
    this.mediaRecorder = mimeType ? new MediaRecorder(this.mediaStream, { mimeType }) : new MediaRecorder(this.mediaStream)
    this.mediaRecorder.ondataavailable = event => {
      if (event.data && event.data.size > 0) this.recordedChunks.push(event.data)
    }
    this.mediaRecorder.onstop = () => this.finishRecording()

    this.quill.disable()
    this.recorderTarget.hidden = false
    this.recordDotTarget.hidden = false
    this.recordStateTarget.textContent = "Recording…"
    this.stopRecordBtnTarget.hidden = false
    this.reRecordBtnTarget.hidden = true
    this.insertRecordBtnTarget.hidden = true
    this.recordPreviewTarget.hidden = true
    this.recordPreviewTarget.removeAttribute("src")

    this.recordSeconds = 0
    this.updateRecordTimer()
    this.recordInterval = setInterval(() => {
      this.recordSeconds += 1
      this.updateRecordTimer()
      if (this.recordSeconds >= 300) this.stopRecording()
    }, 1000)

    this.mediaRecorder.start(250)
  }

  stopRecording() {
    if (this.mediaRecorder && this.mediaRecorder.state !== "inactive") {
      this.mediaRecorder.stop()
    }
    clearInterval(this.recordInterval)
    this.recordInterval = null
    this.stopMediaStream()
  }

  finishRecording() {
    if (!this.recordedChunks?.length) return
    const type = this.mediaRecorder?.mimeType || "audio/webm"
    this.recordedBlob = new Blob(this.recordedChunks, { type })
    this.revokeRecordPreviewUrl()
    this.recordPreviewUrl = URL.createObjectURL(this.recordedBlob)
    this.recordPreviewTarget.src = this.recordPreviewUrl
    this.recordPreviewTarget.hidden = false
    this.recordDotTarget.hidden = true
    this.recordStateTarget.textContent = "Ready to insert"
    this.stopRecordBtnTarget.hidden = true
    this.reRecordBtnTarget.hidden = false
    this.insertRecordBtnTarget.hidden = false
  }

  async insertRecording() {
    if (!this.recordedBlob || this.busy) return
    const type = this.recordedBlob.type || "audio/webm"
    const ext = type.includes("mp4") ? "m4a" : (type.includes("ogg") ? "ogg" : "webm")
    const file = new File([this.recordedBlob], `recording.${ext}`, { type })
    const inserted = await this.uploadAudioFile(file, "Recorded audio")
    if (inserted) this.cancelRecording()
  }

  cancelRecording() {
    if (this.busy) return
    this.cleanupRecorder()
    this.recorderTarget.hidden = true
    this.statusTarget.textContent = ""
    this.quill?.enable()
    if (this.range) this.quill?.setSelection(this.range)
  }

  async uploadAudioFile(file, title) {
    this.busy = true
    this.statusTarget.classList.remove("text-danger")
    this.statusTarget.textContent = "Uploading audio…"
    try {
      const body = new FormData()
      body.append("file", file)
      const response = await this.post(this.audioUploadValue, body)
      const { id } = await response.json()
      const index = (this.range || this.selection()).index
      this.quill.enable()
      this.quill.insertEmbed(index, "questionAudio", { id, title }, "user")
      this.range = { index: index + 1, length: 0 }
      this.quill.setSelection(this.range)
      this.statusTarget.textContent = ""
      return true
    } catch (error) {
      this.error(error.message)
      return false
    } finally {
      this.busy = false
    }
  }

  updateRecordTimer() {
    const mins = String(Math.floor(this.recordSeconds / 60)).padStart(2, "0")
    const secs = String(this.recordSeconds % 60).padStart(2, "0")
    this.recordTimerTarget.textContent = `${mins}:${secs} / 05:00`
  }

  stopMediaStream() {
    if (!this.mediaStream) return
    for (const track of this.mediaStream.getTracks()) track.stop()
    this.mediaStream = null
  }

  revokeRecordPreviewUrl() {
    if (!this.recordPreviewUrl) return
    URL.revokeObjectURL(this.recordPreviewUrl)
    this.recordPreviewUrl = null
  }

  cleanupRecorder() {
    clearInterval(this.recordInterval)
    this.recordInterval = null
    if (this.mediaRecorder) {
      this.mediaRecorder.onstop = null
      if (this.mediaRecorder.state !== "inactive") this.mediaRecorder.stop()
      this.mediaRecorder = null
    }
    this.stopMediaStream()
    this.revokeRecordPreviewUrl()
    this.recordedChunks = []
    this.recordedBlob = null
  }
}
