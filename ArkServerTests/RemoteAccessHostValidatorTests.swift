import Foundation
import MediaServerKit
import Testing
@testable import ArkServer

@Suite(.serialized)
struct RemoteAccessHostValidatorTests {
  @Test
  func normalizesSchemesPathsPortsAndWhitespace() {
    let raw = "https://Mac.Tailnet.ts.net:443/path,  ark.example.net:8080\nmac.tailnet.ts.net"
    let result = RemoteAccessHostValidator.validate(raw)

    #expect(result.validHosts == ["mac.tailnet.ts.net", "ark.example.net"])
    #expect(result.invalidEntries.isEmpty)
    #expect(
      RemoteAccessHostValidator.normalizedStorageString(from: raw)
        == "mac.tailnet.ts.net,ark.example.net"
    )
    #expect(
      RemoteAccessHostValidator.defaultsCommand(for: raw)
        == #"defaults write hr.AllServerForMac extraAllowedHostNames "mac.tailnet.ts.net,ark.example.net""#
    )
  }

  @Test
  func flagsMalformedHostEntries() {
    let result = RemoteAccessHostValidator.validate("bad host, ..invalid, host:badport, good.ts.net")

    #expect(result.validHosts == ["good.ts.net"])
    #expect(result.invalidEntries == ["bad host", "..invalid", "host:badport"])
  }

  @Test
  func validatedHostsAreAcceptedByRequestGuard() {
    let result = RemoteAccessHostValidator.validate("mac.tailnet.ts.net, https://ark.example.net:443")
    let allowlist = Set(result.validHosts)

    #expect(RequestGuard.isAllowedHost("mac.tailnet.ts.net:8080", extraAllowedHosts: allowlist))
    #expect(RequestGuard.isAllowedHost("ark.example.net", extraAllowedHosts: allowlist))
    #expect(RequestGuard.isSameOrigin("https://ark.example.net", hostHeader: "ark.example.net"))
  }
}
