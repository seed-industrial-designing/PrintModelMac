import XCTest
import Combine
#if canImport(AppKit)
import AppKit
#endif
@testable import PrintModel

final class ProgressAlertTests: XCTestCase
{
	func testNotSupportedWithoutHostSupport() async
	{
		let progress = Progress(totalUnitCount: 1)
		do throws(ProgressAlertError) {
			_ = try await progress.presentAlert(.init(message: "A", buttons: [.ok]))
			XCTFail("presentAlert() must throw.")
		} catch {
			XCTAssertEqual(error, .notSupported) //`error` is `ProgressAlertError`.
		}
	}
	
	func testUnsupportedResultIsReturnedWithoutHostSupport() async
	{
		let progress = Progress(totalUnitCount: 1)
		let unsupported = ProgressAlert.Button(identifier: "unsupported", title: "") //Not in the alert.
		let result = await progress.presentAlert(.init(message: "A", buttons: [.ok, .cancel]), unsupportedResult: unsupported)
		XCTAssertEqual(result, unsupported)
	}
	
	func testButtonTitlesAreLocalized()
	{
		XCTAssertNotEqual(ProgressAlert.Button.cancel.title, "ProgressAlert_Button_Cancel")
		XCTAssertNotEqual(ProgressAlert.Button.ok.title, "ProgressAlert_Button_OK")
	}
	
	func testButtonsAreComparedByIdentifier()
	{
		XCTAssertEqual(ProgressAlert.Button(identifier: "cancel", title: "Other Title"), .cancel)
		XCTAssertNotEqual(ProgressAlert.Button(identifier: "print", title: ProgressAlert.Button.cancel.title, role: .cancel), .cancel)
		XCTAssertEqual(ProgressAlert.Button.cancel.id, "cancel")
	}
	
	#if canImport(ObjectiveC)
	
	func testKeyPathUsesPrefixedObjCName()
	{
		XCTAssertEqual((\Progress.alertPresentation)._kvcKeyPathString, "printModel_alertPresentation")
	}
	
	func testAlertsArePresentedOneByOne() async throws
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
		XCTAssertEqual(currentMessage, "A")
		
		presentationA.respond(with: .cancel)
		presentationA.respond(with: .ok) //Ignored.
		let resultA = try await taskA.value
		XCTAssertEqual(resultA, .cancel)
		
		let presentationB = try await waitForPresentation(of: progress, message: "B")
		presentationB.respond(with: .ok)
		let resultB = try await taskB.value
		XCTAssertEqual(resultB, .ok)
		
		try await waitUntil { (progress.alertPresentation == nil) }
		let records = recorder.records
		XCTAssertEqual(records.map(\.message), [nil, "A", nil, "B", nil])
		XCTAssertTrue(records.dropFirst().allSatisfy(\.isOnMainThread)) //The initial value is sent on the subscribing thread.
	}
	
	func testUnsupportedResultIsNotUsedWithHostSupport() async throws
	{
		let progress = Progress(totalUnitCount: 1)
		progress.supportsAlertPresentation = true
		
		let unsupported = ProgressAlert.Button(identifier: "unsupported", title: "")
		let task = Task { await progress.presentAlert(.init(message: "A", buttons: [.ok, .cancel]), unsupportedResult: unsupported) }
		let presentation = try await waitForPresentation(of: progress, message: "A")
		presentation.respond(with: .ok)
		let result = await task.value
		XCTAssertEqual(result, .ok)
	}
	
	func testRespondWithButtonOfAlert() async throws
	{
		let progress = Progress(totalUnitCount: 1)
		progress.supportsAlertPresentation = true
		
		let print = ProgressAlert.Button(identifier: "print", title: "Print", role: .default)
		let task = Task { try await progress.presentAlert(.init(message: "A", buttons: [print, .cancel])) }
		let presentation = try await waitForPresentation(of: progress, message: "A")
		presentation.respond(with: .init(identifier: "unknown", title: "Unknown")) //Not in the alert. Ignored.
		presentation.respond(with: .init(identifier: "print", title: "Host Title"))
		let result = try await task.value
		XCTAssertEqual(result.title, "Print") //The button of the alert is returned.
		XCTAssertEqual(result.role, .default)
	}
	
	#endif
	
	#if canImport(AppKit)
	
	@MainActor func testMakeNSAlert()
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
		XCTAssertEqual(nsAlert.messageText, "M")
		XCTAssertEqual(nsAlert.informativeText, "I")
		XCTAssertEqual(nsAlert.alertStyle, .warning)
		XCTAssertEqual(nsAlert.buttons.map(\.title), ["Print", "Other", ProgressAlert.Button.cancel.title])
		XCTAssertEqual(nsAlert.buttons.map(\.keyEquivalent), ["\r", "", "\u{1b}"])
	}
	
	func testRespondWithModalResponse() async throws
	{
		let progress = Progress(totalUnitCount: 1)
		progress.supportsAlertPresentation = true
		
		let other = ProgressAlert.Button(identifier: "other", title: "Other")
		let task = Task { try await progress.presentAlert(.init(message: "A", buttons: [.ok, other, .cancel])) }
		let presentation = try await waitForPresentation(of: progress, message: "A")
		presentation.respond(withModalResponse: .stop) //Not a button. Ignored.
		presentation.respond(withModalResponse: .alertSecondButtonReturn)
		let result = try await task.value
		XCTAssertEqual(result, other)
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
	
	private func waitUntil(timeout: TimeInterval = 2.0, _ condition: @escaping @MainActor () -> Bool) async throws
	{
		let timeoutDate = Date(timeIntervalSinceNow: timeout)
		while !(await MainActor.run { condition() }) {
			guard (Date() < timeoutDate) else {
				XCTFail("Timed out.")
				throw CancellationError()
			}
			try await Task.sleep(forTimeInterval: 0.01)
		}
	}
	private func waitForPresentation(of progress: Progress, message: String) async throws -> ProgressAlertPresentation
	{
		try await waitUntil { (progress.alertPresentation?.alert.message == message) }
		return await MainActor.run { progress.alertPresentation! }
	}
	
	#endif
}
