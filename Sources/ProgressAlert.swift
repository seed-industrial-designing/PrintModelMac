//
// PrintModelMac
// Copyright © 2015-2026 Seed Industrial Designing Co., Ltd. All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software
// and associated documentation files (the “Software”), to deal in the Software without
// restriction, including without limitation the rights to use, copy, modify, merge, publish,
// distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom
// the Software is furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all copies or
// substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
//

import Foundation
#if canImport(AppKit)
import AppKit
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

// MARK: - Alert

/// Platform independent alert content which a device connection asks the host app to present.
public struct ProgressAlert: Sendable
{
	public enum Style: Sendable
	{
		case informational, warning, critical
	}
	/// Buttons are identified by `identifier`. `title` and `role` are only for presentation.
	public struct Button: Equatable, Identifiable, Sendable
	{
		public enum Role: Sendable
		{
			case normal, `default`, cancel
		}
		
		public var identifier: String
		public var title: String
		public var role = Role.normal
		
		public init(identifier: String, title: String, role: Role = .normal)
		{
			self.identifier = identifier
			self.title = title
			self.role = role
		}
		
		public var id: String { identifier }
		public static func == (lhs: Self, rhs: Self) -> Bool { (lhs.identifier == rhs.identifier) }
		
		public static var cancel: Self { .init(identifier: "cancel", title: LocalizedStringTable.printModel.getLocalizedStringOrKey(forKey: "ProgressAlert_Button_Cancel"), role: .cancel) }
		public static var ok: Self { .init(identifier: "ok", title: LocalizedStringTable.printModel.getLocalizedStringOrKey(forKey: "ProgressAlert_Button_OK"), role: .default) }
	}
	
	public var message: String
	public var informativeText = ""
	public var style = Style.informational
	/// Buttons in order of priority; the first one is the primary button. On macOS, `NSAlert` places the first one rightmost (e.g. `[.ok, .cancel]` shows Cancel on the left of OK).
	public var buttons: [Button]
	
	public init(message: String, informativeText: String = "", style: Style = .informational, buttons: [Button])
	{
		self.message = message
		self.informativeText = informativeText
		self.style = style
		self.buttons = buttons
	}
}

public enum ProgressAlertError: Error
{
	case notSupported //The host app doesn't support presenting alerts.
}

// MARK: - Presentation

/// An alert waiting for the response. The host app presents it and calls `respond(with:)`.
public final class ProgressAlertPresentation: NSObject, @unchecked Sendable //Mutable states are protected by the lock.
{
	public let alert: ProgressAlert
	
	private weak var progress: Progress?
	private let lock = NSLock()
	private var continuation: CheckedContinuation<ProgressAlert.Button, Never>?
	private var hasResponded = false
	
	init(alert: ProgressAlert, progress: Progress)
	{
		self.alert = alert
		self.progress = progress
	}
	
	/// Responds with the button of the alert which has the same identifier. Buttons not in the alert are ignored.
	/// Only the first response is used. Can be called from any thread.
	public func respond(with button: ProgressAlert.Button)
	{
		guard let button = alert.buttons.first(where: { ($0 == button) }) else { return }
		
		lock.lock()
		guard !hasResponded else {
			lock.unlock()
			return
		}
		hasResponded = true
		let continuation = continuation
		self.continuation = nil
		lock.unlock()
		
		continuation?.resume(returning: button)
		#if canImport(ObjectiveC)
		DispatchQueue.main.async { [progress] in
			progress?.finishAlertPresentation(self)
		}
		#endif
	}
	
	fileprivate func waitForResponse(enqueueHandler: @escaping () -> Void) async -> ProgressAlert.Button
	{
		await withCheckedContinuation { continuation in
			lock.lock()
			self.continuation = continuation
			lock.unlock()
			enqueueHandler()
		}
	}
}

// MARK: - Progress

extension ProgressUserInfoKey
{
	static let alertPresentation = Self("PrintModel_alertPresentation")
	static let alertPresentationQueue = Self("PrintModel_alertPresentationQueue")
	static let supportsAlertPresentation = Self("PrintModel_supportsAlertPresentation")
}

extension Progress
{
	/// Whether the host app presents alerts. The host app sets it before passing the progress to device connections.
	public var supportsAlertPresentation: Bool
	{
		get { (userInfo[.supportsAlertPresentation] as? Bool) ?? false }
		set { setUserInfoObject(newValue, forKey: .supportsAlertPresentation) }
	}
	
	/// Asks the host app to present the alert, and returns the button which the user has chosen.
	/// Alerts are presented one by one in the order of calls.
	/// The host app must not cancel the progress while the alert is presented.
	public func presentAlert(_ alert: ProgressAlert) async throws(ProgressAlertError) -> ProgressAlert.Button
	{
		#if canImport(ObjectiveC)
		guard supportsAlertPresentation else { throw .notSupported }
		
		let presentation = ProgressAlertPresentation(alert: alert, progress: self)
		return await presentation.waitForResponse { [self] in
			DispatchQueue.main.async {
				self.enqueueAlertPresentation(presentation)
			}
		}
		#else
		throw .notSupported
		#endif
	}
	/// Same to `presentAlert(_:)`, but returns `unsupportedResult` instead of throwing when the host app can't present alerts.
	/// `unsupportedResult` doesn't need to be one of the buttons of the alert, so a button like `.init(identifier: "unsupported", title: "")` can tell it.
	public func presentAlert(_ alert: ProgressAlert, unsupportedResult: ProgressAlert.Button) async -> ProgressAlert.Button
	{
		do throws(ProgressAlertError) {
			return try await presentAlert(alert)
		} catch {
			switch error {
			case .notSupported:
				return unsupportedResult
			}
		}
	}
}

#if canImport(ObjectiveC)
extension Progress
{
	/// The alert which the host app should present now, or nil. Changes only on the main thread. Observable with KVO and Combine.
	@objc(printModel_alertPresentation) public dynamic var alertPresentation: ProgressAlertPresentation? { userInfo[.alertPresentation] as? ProgressAlertPresentation }
	@objc(keyPathsForValuesAffectingPrintModel_alertPresentation) class var keyPathsForValuesAffectingAlertPresentation: Set<String> { [("userInfo." + ProgressUserInfoKey.alertPresentation.rawValue)] }
	
	private final class AlertPresentationQueue
	{
		var presentations: [ProgressAlertPresentation] = []
	}
	private var alertPresentationQueue: AlertPresentationQueue
	{
		if let queue = userInfo[.alertPresentationQueue] as? AlertPresentationQueue {
			return queue
		}
		let queue = AlertPresentationQueue()
		setUserInfoObject(queue, forKey: .alertPresentationQueue)
		return queue
	}
	private func setAlertPresentation(_ presentation: ProgressAlertPresentation?)
	{
		guard (alertPresentation !== presentation) else { return }
		setUserInfoObject(presentation, forKey: .alertPresentation)
	}
	
	fileprivate func enqueueAlertPresentation(_ presentation: ProgressAlertPresentation)
	{
		dispatchPrecondition(condition: .onQueue(.main))
		
		let queue = alertPresentationQueue
		queue.presentations.append(presentation)
		if (queue.presentations.count == 1) {
			setAlertPresentation(presentation)
		}
	}
	fileprivate func finishAlertPresentation(_ presentation: ProgressAlertPresentation)
	{
		dispatchPrecondition(condition: .onQueue(.main))
		
		let queue = alertPresentationQueue
		guard let index = queue.presentations.firstIndex(where: { ($0 === presentation) }) else { return }
		queue.presentations.remove(at: index)
		guard (index == 0) else { return }
		
		//Passes nil once before the next alert, so that SwiftUI and AppKit can dismiss the current alert.
		setAlertPresentation(nil)
		DispatchQueue.main.async {
			if let next = queue.presentations.first {
				self.setAlertPresentation(next)
			}
		}
	}
}
#endif

// MARK: - AppKit

#if canImport(AppKit)
extension ProgressAlert
{
	/// Buttons are added in the order. Return key is assigned to the default button, and Escape key to the cancel button.
	public func makeNSAlert() -> NSAlert
	{
		let nsAlert = NSAlert()
		nsAlert.messageText = message
		nsAlert.informativeText = informativeText
		nsAlert.alertStyle = switch style {
		case .informational: .informational
		case .warning: .warning
		case .critical: .critical
		}
		for button in buttons {
			let nsButton = nsAlert.addButton(withTitle: button.title)
			nsButton.keyEquivalent = switch button.role {
			case .default: "\r"
			case .cancel: "\u{1b}"
			case .normal: ""
			}
		}
		return nsAlert
	}
}
extension ProgressAlertPresentation
{
	/// Responds with the button of the modal response returned by `NSAlert` made by `ProgressAlert.makeNSAlert()`. Other responses are ignored.
	public func respond(withModalResponse response: NSApplication.ModalResponse)
	{
		let index = (response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
		guard alert.buttons.indices.contains(index) else { return }
		respond(with: alert.buttons[index])
	}
}
#endif

// MARK: - SwiftUI

#if canImport(SwiftUI)
@available(macOS 12, iOS 15, *)
extension ProgressAlert.Button
{
	public var swiftUIRole: ButtonRole?
	{
		switch role {
		case .cancel: .cancel
		case .default, .normal: nil
		}
	}
}
#endif
