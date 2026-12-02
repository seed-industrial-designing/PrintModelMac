import Foundation
import Testing
import Combine
#if canImport(AppKit)
import AppKit
#endif
@testable import PrintModel

// MARK: - Without Host Support

@Test func notSupportedWithoutHostSupport() async
{
	let progress = Progress(totalUnitCount: 1)
	await #expect(throws: ProgressAlertError.notSupported) {
		_ = try await progress.presentAlert(.init(message: "A", buttons: [.ok]))
	}
}

@Test func unsupportedResultIsReturnedWithoutHostSupport() async
{
	let progress = Progress(totalUnitCount: 1)
	let unsupported = ProgressAlert.Button(identifier: "unsupported", title: "") //Not in the alert.
	let result = await progress.presentAlert(.init(message: "A", buttons: [.ok, .cancel]), unsupportedResult: unsupported)
	#expect(result == unsupported)
}

// MARK: - Button

@Test func buttonTitlesAreLocalized()
{
	#expect(ProgressAlert.Button.cancel.title != "ProgressAlert_Button_Cancel")
	#expect(ProgressAlert.Button.ok.title != "ProgressAlert_Button_OK")
}

@Test func buttonsAreComparedByIdentifier()
{
	#expect(ProgressAlert.Button(identifier: "cancel", title: "Other Title") == .cancel)
	#expect(ProgressAlert.Button(identifier: "print", title: ProgressAlert.Button.cancel.title, role: .cancel) != .cancel)
	#expect(ProgressAlert.Button.cancel.id == "cancel")
}

// MARK: - With Host Support

#if canImport(ObjectiveC)

@Test func keyPathUsesPrefixedObjCName()
{
	#expect((\Progress.alertPresentation)._kvcKeyPathString == "printModel_alertPresentation")
}

@Test func alertsArePresentedOneByOne() async throws
{
	let progress = Progress(totalUnitCount: 1)
	progress.supportsAlertPresentation = true
	
	let recorder = Recorder()
	let cancellable = progress.publisher(for: \.alertPresentation)
		.sink { presentation in recorder.append(message: presentation?.alert.message, isOnMainThread: Thread.isMainThread) }
	defer { cancellable.cancel() }
	
	let taskA = Task { try await progress.presentAlert(.init(message: "A", buttons: [.ok, .cancel])) }
	let presentationA = try await waitForPresentation(of: progress, message: "A")
	
	//B waits while A is presented.
	let taskB = Task { try await progress.presentAlert(.init(message: "B", buttons: [.ok])) }
	try await Task.sleep(forTimeInterval: 0.2)
	let currentMessage = await MainActor.run { progress.alertPresentation?.alert.message }
	#expect(currentMessage == "A")
	
	presentationA.respond(with: .cancel)
	presentationA.respond(with: .ok) //Ignored.
	let resultA = try await taskA.value
	#expect(resultA == .cancel)
	
	let presentationB = try await waitForPresentation(of: progress, message: "B")
	presentationB.respond(with: .ok)
	let resultB = try await taskB.value
	#expect(resultB == .ok)
	
	try await waitUntil { (progress.alertPresentation == nil) }
	let records = recorder.records
	#expect(records.map(\.message) == [nil, "A", nil, "B", nil])
	let isAllOnMainThread = records.dropFirst().allSatisfy(\.isOnMainThread) //The initial value is sent on the subscribing thread.
	#expect(isAllOnMainThread)
}

@Test func unsupportedResultIsNotUsedWithHostSupport() async throws
{
	let progress = Progress(totalUnitCount: 1)
	progress.supportsAlertPresentation = true
	
	let unsupported = ProgressAlert.Button(identifier: "unsupported", title: "")
	let task = Task { await progress.presentAlert(.init(message: "A", buttons: [.ok, .cancel]), unsupportedResult: unsupported) }
	let presentation = try await waitForPresentation(of: progress, message: "A")
	presentation.respond(with: .ok)
	let result = await task.value
	#expect(result == .ok)
}

@Test func respondWithButtonOfAlert() async throws
{
	let progress = Progress(totalUnitCount: 1)
	progress.supportsAlertPresentation = true
	
	let print = ProgressAlert.Button(identifier: "print", title: "Print", role: .default)
	let task = Task { try await progress.presentAlert(.init(message: "A", buttons: [print, .cancel])) }
	let presentation = try await waitForPresentation(of: progress, message: "A")
	presentation.respond(with: .init(identifier: "unknown", title: "Unknown")) //Not in the alert. Ignored.
	presentation.respond(with: .init(identifier: "print", title: "Host Title"))
	let result = try await task.value
	#expect(result.title == "Print") //The button of the alert is returned.
	#expect(result.role == .default)
}

#endif

// MARK: - AppKit

#if canImport(AppKit)

@Test @MainActor func makeNSAlert()
{
	let alert = ProgressAlert(
		message: "M",
		informativeText: "I",
		style: .warning,
		buttons: [
			.init(identifier: "print", title: "Print", role: .default),
			.init(identifier: "other", title: "Other"),
			.cancel,
		]
	)
	let nsAlert = alert.makeNSAlert()
	#expect(nsAlert.messageText == "M")
	#expect(nsAlert.informativeText == "I")
	#expect(nsAlert.alertStyle == .warning)
	#expect(nsAlert.buttons.map(\.title) == ["Print", "Other", ProgressAlert.Button.cancel.title])
	#expect(nsAlert.buttons.map(\.keyEquivalent) == ["\r", "", "\u{1b}"])
}

@Test func respondWithModalResponse() async throws
{
	let progress = Progress(totalUnitCount: 1)
	progress.supportsAlertPresentation = true
	
	let other = ProgressAlert.Button(identifier: "other", title: "Other")
	let task = Task { try await progress.presentAlert(.init(message: "A", buttons: [.ok, other, .cancel])) }
	let presentation = try await waitForPresentation(of: progress, message: "A")
	presentation.respond(withModalResponse: .stop) //Not a button. Ignored.
	presentation.respond(withModalResponse: .alertSecondButtonReturn)
	let result = try await task.value
	#expect(result == other)
}

#endif

// MARK: - Utilities

private final class Recorder: @unchecked Sendable
{
	private let lock = NSLock()
	private var _records: [(message: String?, isOnMainThread: Bool)] = []
	
	var records: [(message: String?, isOnMainThread: Bool)]
	{
		lock.lock(); defer { lock.unlock() }
		return _records
	}
	func append(message: String?, isOnMainThread: Bool)
	{
		lock.lock(); defer { lock.unlock() }
		_records.append((message, isOnMainThread))
	}
}

#if canImport(ObjectiveC)

private struct TimeoutError: Error { }

private func waitUntil(timeout: TimeInterval = 2.0, _ condition: @escaping @MainActor () -> Bool) async throws
{
	let timeoutDate = Date(timeIntervalSinceNow: timeout)
	while !(await MainActor.run { condition() }) {
		guard (Date() < timeoutDate) else { throw TimeoutError() }
		try await Task.sleep(forTimeInterval: 0.01)
	}
}
private func waitForPresentation(of progress: Progress, message: String) async throws -> ProgressAlertPresentation
{
	try await waitUntil { (progress.alertPresentation?.alert.message == message) }
	return try await MainActor.run { try #require(progress.alertPresentation) }
}

#endif
