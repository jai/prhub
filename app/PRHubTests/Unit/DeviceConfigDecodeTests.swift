import Foundation
@testable import PRHubCore
import Testing

struct DeviceConfigDecodeTests {
    private func decode(_ json: String) throws -> DeviceConfig {
        try JSONDecoder().decode(DeviceConfig.self, from: Data(json.utf8))
    }

    @Test func readsAPRWorkersConfig() throws {
        let config = try decode("""
        {"features":{"ask_ai":true,"key_lines":true,"rewrite":false,"feedback":false,"push":true,"webhooks":false,
        "teleport":true},"login":"alex","orgs":["acme"]}
        """)
        #expect(config.features == [.askAI, .keyLines, .push])
        #expect(config.login == "alex")
        #expect(config.orgs == ["acme"])
        // The encoded value decodes unchanged.
        let saved = try JSONDecoder().decode(DeviceConfig.self, from: JSONEncoder().encode(config))
        #expect(saved == config)
    }

    @Test func aWorkerThatCouldNotAskGitHubHasNoLoginAndNoOrgs() throws {
        let config = try decode(#"{"features":{"push":"yes"},"login":null}"#)
        #expect(config.features.isEmpty)
        #expect(config.login == nil && config.orgs == nil)
    }

    @Test func settingsSaysWhichAIFeaturesTheWorkerHas() {
        #expect(DeviceConfig(features: [.askAI, .rewrite]).aiWords == "Ask AI, Rewrite")
        #expect(DeviceConfig(features: [.push]).aiWords == "Off: no Anthropic key on the Worker")
    }

    @Test func theConfigSaysWhetherToSend() throws {
        let on = try JSONDecoder().decode(DeviceConfig.self, from: Data(#"{"features":{},"metrickit":true}"#.utf8))
        let off = try JSONDecoder().decode(DeviceConfig.self, from: Data(#"{"features":{}}"#.utf8))
        #expect(on.metricKit)
        #expect(!off.metricKit)
        let again = try JSONDecoder().decode(DeviceConfig.self, from: JSONEncoder().encode(on))
        #expect(again.metricKit, "preserved by encoding and decoding")
    }

    @Test func theMissingAIKeyFlagIsExplicitAndSurvivesCaching() throws {
        let required = try decode(#"{"features":{},"hosted":true,"ai_key_required":true}"#)
        let legacy = try decode(#"{"features":{},"hosted":true}"#)
        #expect(required.aiKeyRequired)
        #expect(!legacy.aiKeyRequired)

        let saved = try JSONDecoder().decode(DeviceConfig.self, from: JSONEncoder().encode(required))
        #expect(saved == required)
        let encodedLegacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any]
        #expect(encodedLegacy?["ai_key_required"] == nil)
    }

    @MainActor
    @Test func aiFeatureModelsDecodeRoundTripAndFlowIntoPRKitConfiguration() throws {
        let config = try decode("""
        {
          "features": {"ask_ai": true, "key_lines": true},
          "login": "alex",
          "ai": {
            "features": {
              "ask": {
                "default": {"model": "claude-opus-5-5", "effort": "medium"},
                "allowed": [
                  {"model": "claude-sonnet-5-5", "label": "Sonnet 5.5", "efforts": ["low", "medium"]},
                  {"model": "claude-opus-5-5", "label": "Opus 5.5", "efforts": ["low", "medium", "high"]}
                ]
              }
            }
          }
        }
        """)
        let ask = try #require(config.ai?.features.ask)
        #expect(ask.default == PRAIModelChoice(model: "claude-opus-5-5", effort: "medium"))
        #expect(ask.allowed.map(\.model) == ["claude-sonnet-5-5", "claude-opus-5-5"])
        #expect(ask.allowed[0].efforts == ["low", "medium"])

        let saved = try JSONDecoder().decode(DeviceConfig.self, from: JSONEncoder().encode(config))
        #expect(saved == config)

        let prKit = PRHubPRHost.configuration(config)
        #expect(prKit.askModels == ask)
        #expect(PRHubPRHost.configuration(nil).askModels == nil)
    }
}
