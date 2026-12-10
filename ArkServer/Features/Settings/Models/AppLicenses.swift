import Foundation

/// アプリ本体およびサードパーティ依存ライブラリのライセンス情報。
nonisolated enum AppLicenses {
  static let resourceName = "THIRD_PARTY_LICENSES"
  static let resourceExtension = "txt"
  static let projectLicenseSummary = "MIT License — Copyright (c) 2024-2026 HR0101"

  static func bundledResourceURL(in bundle: Bundle = .main) -> URL? {
    bundle.url(forResource: resourceName, withExtension: resourceExtension)
      ?? bundle.url(forResource: resourceName, withExtension: resourceExtension, subdirectory: "Resources")
  }

  static func loadThirdPartyLicensesText(in bundle: Bundle = .main) -> String {
    if let url = bundledResourceURL(in: bundle),
       let text = try? String(contentsOf: url, encoding: .utf8),
       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return text
    }
    return fallbackNoticeText
  }

  private static let fallbackNoticeText = """
    ArkServer
    Copyright (c) 2024-2026 HR0101
    Licensed under the MIT License (see LICENSE in repository root).

    ================================================================================
    Third-Party Software Notices and Licenses
    ================================================================================

    1. Swifter (https://github.com/httpswift/swifter) — Version 1.5.0
       License: BSD-3-Clause

    Copyright (c) 2014, Damian Kołakowski
    All rights reserved.

    Redistribution and use in source and binary forms, with or without
    modification, are permitted provided that the following conditions are met:

    * Redistributions of source code must retain the above copyright notice, this
      list of conditions and the following disclaimer.

    * Redistributions in binary form must reproduce the above copyright notice,
      this list of conditions and the following disclaimer in the documentation
      and/or other materials provided with the distribution.

    * Neither the name of the {organization} nor the names of its
      contributors may be used to endorse or promote products derived from
      this software without specific prior written permission.

    THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
    AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
    IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
    DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
    FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
    DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
    SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
    CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
    OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
    OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
    """
}
