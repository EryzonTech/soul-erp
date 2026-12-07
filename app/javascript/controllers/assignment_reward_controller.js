import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { url: String }

  connect() {
    this.request = new AbortController()
    this.attempts = 0
    this.check(this.request.signal)
  }

  disconnect() {
    this.request.abort()
    clearTimeout(this.timer)
  }

  async check(signal) {
    try {
      const response = await fetch(this.urlValue, { signal, headers: { Accept: "text/vnd.turbo-stream.html" } })
      if (signal.aborted || response.redirected) return
      if (response.status === 202 || response.status >= 500) {
        this.retry(signal)
      } else if (response.status === 200 && response.headers.get("Content-Type")?.includes("text/vnd.turbo-stream.html")) {
        const stream = await response.text()
        if (!signal.aborted && this.element.isConnected) window.Turbo.renderStreamMessage(stream)
      }
    } catch {
      if (!signal.aborted) this.retry(signal)
    }
  }

  retry(signal) {
    const delay = this.attempts++ < 10 ? 1000 : 15000
    this.timer = setTimeout(() => this.check(signal), delay)
  }
}
