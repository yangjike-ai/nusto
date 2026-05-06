import Foundation

struct RemoteCredentialStore {
    var settings: SettingsModel.Remote

    var isRegistered: Bool {
        settings.macDeviceId?.isEmpty == false && settings.macAccessToken?.isEmpty == false
    }

    var bearerToken: String? {
        settings.macAccessToken
    }

    mutating func applyRegistration(_ response: RemoteRegisterResponse) {
        settings.macDeviceId = response.macDeviceId
        settings.macAccessToken = response.macAccessToken
    }

    mutating func clearRegistration() {
        settings.macDeviceId = nil
        settings.macAccessToken = nil
        settings.enabled = false
    }
}
