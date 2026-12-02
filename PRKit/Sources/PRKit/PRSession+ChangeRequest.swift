import DurableNetworking
import PRKitCore
import PRKitDesign
import SwiftUI

extension PRSession {
    /// Whether this Worker supports AI change-request checks (same subscription/API capability as key lines).
    var offersChangeRequestCheck: Bool {
        offersKeyLines
    }

    /// Standing change-request metadata for this PR while the viewer's change request is still blocking it.
    /// Clears immediately when the viewer submits an approval or dismissal in this session.
    var changeRequestInfo: PRChangeRequestInfo? {
        if let state = content?.detail.listState, state == .merged || state == .closed {
            return nil
        }
        if let yours = model.yourReview(on: ref), yours != .changesRequested {
            return nil
        }
        return model.changeRequestInfo(for: ref) ?? initialChangeRequestInfo
    }

    /// Stable task key so `PRDescriptionView` reloads the check when the PR moves to a new head or new re-request update.
    var changeRequestTaskKey: String {
        let head = content?.detail.head ?? ""
        let key = changeRequestInfo?.checkKey ?? ""
        let reRequested = changeRequestInfo?.reRequested == true ? "1" : "0"
        return "\(head)|\(reRequested)|\(key)"
    }

    /// Loads the cached or live change-request AI check once when the PR has been re-requested after the viewer's change request.
    func loadChangeRequestCheckIfNeeded() async {
        guard let info = changeRequestInfo, info.reRequested, let key = info.checkKey,
              let head = content?.detail.head
        else {
            return
        }
        if case let .ready(existing) = changeRequestCheck, existing.head == head, existing.checkKey == key {
            return
        }
        if case .idle = changeRequestCheck, info.check?.status == .failed {
            changeRequestCheck = .failed(
                info.check?.error ?? "Could not check whether your requested changes were addressed."
            )
            return
        }
        let cacheKey = Self.changeRequestCacheKey(ref: ref, head: head, checkKey: key)
        if let saved = model.kept(cacheKey, as: PRChangeRequestCheck.self) {
            changeRequestCheck = .ready(saved)
            model.updateChangeRequestCheck(saved.summaryRow, for: ref, checkKey: key)
            return
        }
        guard offersChangeRequestCheck || info.check != nil else {
            return
        }
        await loadChangeRequestCheck(retry: false)
    }

    /// Fetches or re-runs the AI change-request check for the current head and update fingerprint.
    func loadChangeRequestCheck(retry: Bool = false, afterMove: Bool = false) async {
        guard let info = changeRequestInfo, info.reRequested, let key = info.checkKey,
              let head = content?.detail.head
        else {
            return
        }
        let cacheKey = Self.changeRequestCacheKey(ref: ref, head: head, checkKey: key)
        if !retry, let saved = model.kept(cacheKey, as: PRChangeRequestCheck.self) {
            changeRequestCheck = .ready(saved)
            model.updateChangeRequestCheck(saved.summaryRow, for: ref, checkKey: key)
            return
        }
        withAnimation(AppMotion.swap) { changeRequestCheck = .checking }
        if retry || info.check == nil {
            model.updateChangeRequestCheck(.init(status: .checking), for: ref, checkKey: key)
        }
        do {
            let answer = try await model.changeRequestCheck(
                ref: ref, head: head, info: info, checkKey: key, retry: retry, keep: cacheKey
            )
            guard content?.detail.head == head else {
                return
            }
            withAnimation(AppMotion.swap) { changeRequestCheck = .ready(answer) }
            model.updateChangeRequestCheck(answer.summaryRow, for: ref, checkKey: key)
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch is PRAIHeadMoved where !afterMove {
            if await readNewestCommit() {
                await loadChangeRequestCheck(retry: false, afterMove: true)
            } else {
                withAnimation(AppMotion.swap) {
                    changeRequestCheck = .failed("This PR moved to a newer commit. Pull to refresh and check again.")
                }
            }
        } catch {
            let message = error.localizedDescription
            withAnimation(AppMotion.swap) { changeRequestCheck = .failed(message) }
            if retry {
                model.updateChangeRequestCheck(.init(status: .failed, error: message), for: ref, checkKey: key)
            }
        }
    }

    static func changeRequestCacheKey(ref: PullRequestRef, head: String, checkKey: String) -> InboxKey {
        InboxKey("change-request-v1-\(ref.repo)/\(ref.number)/\(head)/\(checkKey)")
    }
}
