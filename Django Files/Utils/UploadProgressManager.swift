//
//  UploadProgressManager.swift
//  Django Files
//

import ActivityKit
import DFUploadShared
import SwiftUI
import UIKit

@MainActor
final class UploadProgressManager: ObservableObject {
    struct Upload: Identifiable {
        let id: UUID
        var filename: String
        var thumbnail: UIImage?
        var progress: Double
    }

    @Published private(set) var uploads: [Upload] = []
    @Published private(set) var completedCount: Int = 0
    @Published private(set) var totalCount: Int = 0

    private var activeTasks: [Task<Void, Never>] = []
    private var activity: Activity<DFUploadActivityAttributes>?
    private var activityServerHost: String?
    private var successfulCount = 0
    private var lastActivityState: DFUploadActivityAttributes.ContentState?
    private var activityUpdate: Task<Void, Never>?
    private var endingActivityID: String?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    var isUploading: Bool { !uploads.isEmpty }

    var currentUpload: Upload? { uploads.first }

    var currentIndex: Int { min(completedCount + 1, totalCount) }

    /// Cumulative session progress: completed files plus the in-progress fraction of the current file,
    /// divided by total files in this session.
    var cumulativeProgress: Double {
        guard totalCount > 0 else { return 0 }
        let currentFraction = currentUpload?.progress ?? 0
        return (Double(completedCount) + currentFraction) / Double(totalCount)
    }

    func start(filename: String, thumbnail: UIImage? = nil, serverHost: String?) -> UUID {
        if uploads.isEmpty {
            completedCount = 0
            totalCount = 0
            successfulCount = 0
            activityServerHost = serverHost
        }
        totalCount += 1
        let upload = Upload(id: UUID(), filename: filename, thumbnail: thumbnail, progress: 0)
        uploads.append(upload)
        updateActivity()
        return upload.id
    }

    /// Request the activity before the app enters the background, while ActivityKit permits it.
    func appWillResignActive() {
        guard !uploads.isEmpty, activity == nil else { return }
        startActivity()
    }

    /// Call when the app returns to the foreground. The in-app accessory bar takes over,
    /// so the Live Activity is no longer needed.
    func appDidBecomeActive() {
        endActivity()
        endBackgroundTime()
        // Clean up an activity left behind if the process was terminated during an upload.
        let remainingActivities = Activity<DFUploadActivityAttributes>.activities.filter {
            $0.id != endingActivityID
        }
        Task {
            for activity in remainingActivities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func appDidEnterBackground() {
        guard !uploads.isEmpty, backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish uploads") { [weak self] in
            self?.endActivity()
            self?.endBackgroundTime()
        }
    }

    func setThumbnail(id: UUID, image: UIImage) {
        guard let index = uploads.firstIndex(where: { $0.id == id }) else { return }
        uploads[index].thumbnail = image
    }

    func update(id: UUID, progress: Double) {
        guard let index = uploads.firstIndex(where: { $0.id == id }) else { return }
        uploads[index].progress = max(0, min(1, progress))
        updateActivity()
    }

    func finish(id: UUID, succeeded: Bool) {
        guard uploads.contains(where: { $0.id == id }) else { return }
        uploads.removeAll { $0.id == id }
        completedCount += 1
        if succeeded { successfulCount += 1 }
        if uploads.isEmpty {
            activeTasks.removeAll()
            endActivity(finalState: currentContentState(isComplete: true))
        } else {
            updateActivity()
        }
    }

    func register(task: Task<Void, Never>) {
        activeTasks.append(task)
    }

    func cancelAll() {
        for task in activeTasks { task.cancel() }
        activeTasks.removeAll()
        uploads.removeAll()
        completedCount = 0
        totalCount = 0
        endActivity()
        endBackgroundTime()
    }

    // MARK: - Live Activity

    private func startActivity() {
        guard activity == nil else { return }
        let info = ActivityAuthorizationInfo()
        guard info.areActivitiesEnabled else { return }
        let attrs = DFUploadActivityAttributes(serverHost: activityServerHost)
        let state = currentContentState(isComplete: false)
        do {
            activity = try Activity.request(
                attributes: attrs,
                content: ActivityContent(state: state, staleDate: .now + 3600)
            )
            lastActivityState = state
        } catch {
            NSLog("[UploadProgress] Activity.request failed: %@", String(describing: error))
        }
    }

    private func updateActivity() {
        guard let activity else { return }
        let state = currentContentState(isComplete: false)
        if let lastActivityState, abs(state.progress - lastActivityState.progress) < 0.02,
           state.uploadedCount == lastActivityState.uploadedCount,
           state.totalCount == lastActivityState.totalCount {
            return
        }
        lastActivityState = state
        activityUpdate = Task { [previous = activityUpdate] in
            await previous?.value
            await activity.update(ActivityContent(state: state, staleDate: .now + 3600))
        }
    }

    private func endActivity(finalState: DFUploadActivityAttributes.ContentState? = nil) {
        guard let activity else {
            if finalState != nil { endBackgroundTime() }
            return
        }
        self.activity = nil
        lastActivityState = nil
        endingActivityID = activity.id
        activityUpdate = Task { [previous = activityUpdate] in
            await previous?.value
            await activity.end(
                finalState.map { ActivityContent(state: $0, staleDate: nil) },
                dismissalPolicy: finalState == nil ? .immediate : .after(.now + 15)
            )
            if endingActivityID == activity.id {
                endingActivityID = nil
            }
            if finalState != nil, uploads.isEmpty { endBackgroundTime() }
        }
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func currentContentState(isComplete: Bool) -> DFUploadActivityAttributes.ContentState {
        DFUploadActivityAttributes.ContentState(
            progress: cumulativeProgress,
            uploadedCount: successfulCount,
            totalCount: totalCount,
            isComplete: isComplete
        )
    }
}

struct UploadProgressAccessoryView: View {
    @EnvironmentObject private var manager: UploadProgressManager

    var body: some View {
        HStack(spacing: 12) {
            Button {
                manager.cancelAll()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel upload")

            iconView
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(manager.currentUpload?.filename ?? "Uploading…")
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    if manager.totalCount > 1 {
                        Text("\(manager.currentIndex) of \(manager.totalCount)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .layoutPriority(1)
                    }
                    ProgressView(value: manager.cumulativeProgress)
                        .progressViewStyle(.linear)
                }
            }

            Text("\(Int(manager.cumulativeProgress * 100))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var iconView: some View {
        if let thumbnail = manager.currentUpload?.thumbnail {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(.tint.opacity(0.15))
                .overlay {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                }
        }
    }
}
