import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import PrintModel

#if os(macOS)
@Test func fourCharString()
{
	#expect(NSFileTypeForHFSTypeCode(.init(Int32(fourCharString: "abcd"))) == "\'abcd\'")
}
#endif

@Test func deviceDescriptorDeserialization() throws
{
	let json = """
	[
		{
			"modelName": "Animal",
			"isDisabled": true,
			"printerType": "animal",
			"headDotCount": 384,
			"dpi": 600,
			"hidesDpi": true,
			"colorAbility": "fullColor",
			"transportTypes": ["usb", "wifi"],
			"canvases": [
				{
					"identifier": "default",
					"size_mm": {
						"width": 210,
						"height": 297
					}
				}
			],
			"parameterProperties": [
				{
					"identifier": "paperKind",
					"type": "pick",
					"defaultValue": "glossy",
					"items": [
						"plain",
						"glossy"
					]
				}
			],
			"offsetBases": ["top", "center"],
			"maintenanceActions": [
				{
					"identifier": "cleaning"
				}
			]
		},
		{
			"modelName": "Dog",
			"baseModelName": "Animal",
			"printerType": "animal",
			"maintenanceActions": [
				{
					"identifier": "sniff",
					"visibility": "debug"
				}
			],
			"additionalInfos": {
				"food": {
					"kind": "meat"
				}
			}
		}
	]
	"""
	let containers = try JSONDecoder().decode([DeviceDescriptor.SerializedInfoContainer].self, from: Data(json.utf8))
	
	guard case .base(let base) = containers.first else {
		Issue.record("The first container is not base.")
		return
	}
	guard case .override(let override) = containers.last else {
		Issue.record("The last container is not override.")
		return
	}
	
	let dog = override.connected(base: base)
	struct Food: DeviceAdditionalInfo
	{
		static let key = "food"
		var kind = ""
	}
	let additionalInfos = try #require(dog.additionalInfos)
	#expect(try additionalInfos.value(of: Food.self).kind == "meat")
}
