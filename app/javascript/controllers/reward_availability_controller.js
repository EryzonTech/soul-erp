import { Controller } from "@hotwired/stimulus"
import { createConsumer } from "@rails/actioncable"

export default class extends Controller {
  static targets = ["notice", "link", "announcement"]
  static values = { url: String, latest: Number }

  connect() {
    this.consumer = createConsumer()
    this.startPolling()
    this.subscription = this.consumer.subscriptions.create("RewardAvailabilityChannel", {
      connected: () => {
        this.stopPolling()
        this.refresh()
      },
      received: () => this.refresh(),
      disconnected: () => this.startPolling(),
      rejected: () => this.startPolling()
    })
  }

  disconnect() {
    this.subscription?.unsubscribe()
    this.consumer?.disconnect()
    this.subscription = null
    this.stopPolling()
    this.request?.abort()
    this.request = null
    this.dashboardRequest?.abort()
    this.dashboardRequest = null
    this.refreshAgain = false
  }

  dismiss() {
    this.noticeTarget.hidden = true
    this.announcementTarget.textContent = ""
  }

  acknowledge({ detail: { cardId } }) {
    this.latestValue = Math.max(this.latestValue, cardId)
    if (Number(this.linkTarget.dataset.cardId) === cardId) this.dismiss()
    const badge = document.querySelector("[data-reward-ready]")
    if (badge) badge.hidden = false
  }

  startPolling() {
    this.pollTimer ??= setInterval(() => this.refresh(), 15000)
  }

  stopPolling() {
    clearInterval(this.pollTimer)
    this.pollTimer = null
  }

  async refresh() {
    if (document.hidden) return
    if (this.request) {
      this.refreshAgain = true
      return
    }

    const request = new AbortController()
    this.request = request
    try {
      const response = await fetch(this.urlValue, { signal: request.signal, headers: { Accept: "application/json" } })
      if (!response.ok || response.redirected || request.signal.aborted) return

      const { card_id: cardId, scratch_url: scratchUrl } = await response.json()
      if (request.signal.aborted) return

      const badge = document.querySelector("[data-reward-ready]")
      if (badge) badge.hidden = !cardId
      if (cardId > this.latestValue && scratchUrl) {
        const wasVisible = !this.noticeTarget.hidden
        this.latestValue = cardId
        this.linkTarget.href = scratchUrl
        this.linkTarget.dataset.cardId = cardId
        this.noticeTarget.dataset.live = "true"
        this.noticeTarget.hidden = false
        if (wasVisible) {
          for (const animation of this.noticeTarget.getAnimations?.({ subtree: true }) || []) {
            animation.currentTime = 0
            animation.play()
          }
        }
        this.announcementTarget.textContent = "You earned a scratch card!"
        this.dashboardPending = true
        this.refreshDashboard()
      }
    } catch (error) {
      if (error.name !== "AbortError") console.warn("Couldn’t check for new scratch cards.")
    } finally {
      if (this.request === request) {
        this.request = null
        if (this.refreshAgain) {
          this.refreshAgain = false
          this.refresh()
        }
      }
    }
  }

  async refreshDashboard() {
    if (!this.dashboardPending || this.dashboardRequest || !document.getElementById("participant-rewards-dashboard")) return
    if (document.querySelector(".scratch-dialog[open]")) return

    const request = new AbortController()
    this.dashboardRequest = request
    this.dashboardPending = false
    const url = new URL(window.location.href)
    url.searchParams.delete("open_card")
    url.searchParams.delete("revealed")
    url.hash = ""

    try {
      const response = await fetch(url, { signal: request.signal, headers: { Accept: "text/vnd.turbo-stream.html" } })
      if (!response.ok || response.redirected || !response.headers.get("Content-Type")?.includes("text/vnd.turbo-stream.html")) return

      const stream = await response.text()
      if (request.signal.aborted) return
      if (document.querySelector(".scratch-dialog[open]")) {
        this.dashboardPending = true
        return
      }
      window.Turbo.renderStreamMessage(stream)
    } catch (error) {
      if (error.name !== "AbortError") console.warn("Couldn’t refresh the scratch card list.")
    } finally {
      if (this.dashboardRequest === request) {
        this.dashboardRequest = null
        this.refreshDashboard()
      }
    }
  }
}
