import { pushMode } from "./apns.ts";
import type { AppLatest } from "./app-latest.ts";
import { AI_KEY_REQUIRED, makesAnswers, onApiKey, onSubscription } from "./agent-container.ts";
import { type AiProblem, askSetupProblem, savedAskSetupCode } from "./ai-problem.ts";
import { type Env, isSet } from "./env.ts";
import { feedbackDirectURL } from "./feedback-token.ts";
import { metricKitOn } from "./metrickit.ts";
import { type LimitName, limitsConfig, limitsOf } from "./limits.ts";
import {
  type AiConfig,
  type AiFeature,
  type FeatureModels,
  featureModels,
  parseAiConfig,
} from "./models.ts";

/** `GET /device/config` (docs/api.md): what this Worker can serve, so the app shows only that. */
export interface DeviceConfig {
  features: {
    ask_ai: boolean;
    key_lines: boolean;
    rewrite: boolean;
    feedback: boolean;
    push: boolean;
    webhooks: boolean;
    search: boolean;
  };
  /** Whose PRs these are. Null when GitHub could not be asked. */
  login: string | null;
  /** The owners the app filters to by default, from `GITHUB_ORGS`. Absent when it is unset. */
  orgs?: string[];
  /** Model and effort per AI feature that is on. Absent when none is. */
  ai?: { features: Partial<Record<AiFeature, FeatureModels>> };
  /** A signed-in hosted user needs their own Anthropic key to use AI. */
  ai_key_required?: true;
  /** Why Ask setup failed for this person's own key. */
  ask_problem?: string;
  /** Each limit in force in this Worker's mode, in its unit; null is off (docs/api.md, "Limits"). */
  limits: Partial<Record<LimitName, number | null>>;
  /**
   * FeedbackKit's direct path: its Worker's root, where the app sends feedback itself with a token from
   * `POST /feedback/token`. Absent: feedback goes through this Worker's `/feedback` routes.
   */
  feedback_direct?: { url: string };
  /** The newest build each TestFlight group can install (`app-latest.ts`). Absent when it could not be read. */
  app_latest?: AppLatest;
  /** True when the phone sends its MetricKit reports (`metrickit.ts`). Absent when it does not. */
  metrickit?: true;
}

let parsed: { key: string; config: AiConfig } | null = null;

/** The AI model config, parsed once per isolate and per value of its vars. */
export function aiConfigOf(
  env: Pick<Env, "AI_MODELS_ALLOWED" | "AI_EFFORT_MAX" | "AI_DEFAULTS">,
): AiConfig {
  const key = JSON.stringify([env.AI_MODELS_ALLOWED, env.AI_EFFORT_MAX, env.AI_DEFAULTS]);
  if (parsed?.key !== key) {
    parsed = { key, config: parseAiConfig(env) };
  }
  return parsed.config;
}

export function askConfigured(env: Env): boolean {
  return onSubscription(env) || askApiKeyConfigured(env);
}

export function askApiKeyConfigured(env: Env): boolean {
  return (
    onApiKey(env) &&
    [env.ASK_AGENT_ID, env.ASK_ENVIRONMENT_ID, env.ASK_VAULT_ID, env.ASK_CREDENTIAL_ID].every(
      isSet,
    ) &&
    (isSet(env.ASK_ANTHROPIC_API_KEY) || isSet(env.ANTHROPIC_API_KEY))
  );
}

/** Setup guidance for signed-in hosted users, including keys saved before the cause was recorded. */
export function hostedAiSetupProblem(env: Env): AiProblem | null {
  if (!isSet(env.SIGNED_IN_USER_ID) || !onApiKey(env) || onSubscription(env)) {
    return null;
  }
  if (!isSet(env.ANTHROPIC_API_KEY)) {
    return { code: "anthropic_key_required", error: AI_KEY_REQUIRED };
  }
  return askApiKeyConfigured(env) ? null : askSetupProblem(savedAskSetupCode(env.ASK_SETUP_CODE));
}

export function hostedAiSetupMessage(env: Env): string | null {
  return hostedAiSetupProblem(env)?.error ?? null;
}

/** Feedback goes to the FeedbackKit Worker, which keeps every app's. */
export function featureKitConfigured(env: Env): boolean {
  return (
    (env.FEEDBACKKIT !== undefined || isSet(env.FEEDBACKKIT_URL)) &&
    isSet(env.FEEDBACKKIT_TOKEN) &&
    isSet(env.FEEDBACKKIT_APP)
  );
}

/** Each feature is on when what serves it is configured; nothing is a separate switch. */
export function deviceConfig(env: Env, login: string | null, latest?: AppLatest): DeviceConfig {
  const model = makesAnswers(env);
  // The hosted fallback config has no GitHub grant. Leave setup guidance to an authenticated read.
  const needsKey =
    !model && isSet(env.GITHUB_TOKEN) && hostedAiSetupMessage(env) === AI_KEY_REQUIRED;
  const orgs = (env.GITHUB_ORGS ?? "")
    .split(",")
    .map((org) => org.trim())
    .filter(Boolean);
  const ask = askConfigured(env);
  const askProblem = isSet(env.ANTHROPIC_API_KEY) ? hostedAiSetupProblem(env) : null;
  const on = (
    [
      ["key_lines", model],
      ["rewrite", model],
      ["ask", ask],
    ] as [AiFeature, boolean][]
  )
    .filter(([, isOn]) => isOn)
    .map(([feature]) => feature);
  const ai = aiConfigOf(env);
  const direct = feedbackDirectURL(env);
  return {
    features: {
      ask_ai: ask,
      key_lines: model,
      rewrite: model,
      feedback: featureKitConfigured(env),
      push: pushMode(env) !== "none",
      webhooks: isSet(env.WEBHOOK_SECRET),
      search: env.SEARCH_DB !== undefined,
    },
    login,
    ...(orgs.length > 0 ? { orgs } : {}),
    ...(on.length > 0
      ? {
          ai: {
            features: Object.fromEntries(
              on.map((feature) => [feature, featureModels(ai, feature)]),
            ),
          },
        }
      : {}),
    ...(needsKey ? { ai_key_required: true as const } : {}),
    ...(askProblem ? { ask_problem: askProblem.error } : {}),
    limits: limitsConfig(limitsOf(env)),
    ...(direct && featureKitConfigured(env) ? { feedback_direct: { url: direct } } : {}),
    ...(latest ? { app_latest: latest } : {}),
    ...(metricKitOn(env) ? { metrickit: true as const } : {}),
  };
}
