import Anthropic from "@anthropic-ai/sdk";

export interface AiProblem {
  code: string;
  error: string;
}

export const ANTHROPIC_BILLING = {
  code: "anthropic_billing",
  error:
    "Anthropic says this account has a billing or credit problem. Add billing or credits at console.anthropic.com, then try again.",
} as const;

const ASK_SETUP_MESSAGES = {
  anthropic_billing: ANTHROPIC_BILLING.error,
  ask_github_app_missing:
    "PR Hub's GitHub App isn't configured for Ask AI. Contact PR Hub support. Key lines still work.",
  ask_managed_agents_denied:
    "Anthropic denied this key access to Claude Managed Agents. Ask your Anthropic admin for access, then save the key again. Key lines still work.",
  ask_zero_data_retention:
    "Ask AI can't use a workspace with zero data retention. Use a workspace your organization allows for Managed Agents. Key lines still work.",
  ask_setup_incomplete:
    "Ask AI setup didn't finish. Save your Anthropic API key again in Settings > AI.",
} as const;

export type AskSetupCode = keyof typeof ASK_SETUP_MESSAGES;

export function askSetupProblem(code: AskSetupCode): AiProblem {
  return { code, error: ASK_SETUP_MESSAGES[code] };
}

export function savedAskSetupCode(value: string | undefined): AskSetupCode {
  return value && Object.hasOwn(ASK_SETUP_MESSAGES, value)
    ? (value as AskSetupCode)
    : "ask_setup_incomplete";
}

// Anthropic has returned the exhausted-credit message as a 400 and also documents HTTP 402 for billing.
export function anthropicBillingFailed(status: number | undefined, message = ""): boolean {
  return status === 402 || (status === 400 && /\bcredit balance is too low\b/i.test(message));
}

export function askSetupFailure(error: unknown): AskSetupCode {
  if (error instanceof Anthropic.APIError) {
    if (error.status === 401) {
      return "ask_setup_incomplete";
    }
    if (anthropicBillingFailed(error.status, error.message)) {
      return "anthropic_billing";
    }
    if (/\b(?:zero[\s-]+data[\s-]+retention|zdr)\b/i.test(error.message)) {
      return "ask_zero_data_retention";
    }
    if (error.status === 403 || error.status === 404) {
      return "ask_managed_agents_denied";
    }
  }
  return "ask_setup_incomplete";
}

/** A failure whose message was written by PR Hub and is safe to show and log. */
export class AiRefusal extends Error {
  readonly problem: AiProblem;

  constructor(problem: AiProblem) {
    super(problem.error);
    this.problem = problem;
  }
}

export function anthropicRunProblem(error: unknown): AiProblem | null {
  if (!(error instanceof Anthropic.APIError)) {
    return null;
  }
  if (anthropicBillingFailed(error.status, error.message)) {
    return ANTHROPIC_BILLING;
  }
  switch (error.status) {
    case 401:
      return {
        code: "anthropic_key_invalid",
        error: "Anthropic rejected this API key. Save an active key in Settings > AI.",
      };
    case 403:
      return {
        code: "anthropic_access_denied",
        error:
          "Anthropic denied this request. Ask your Anthropic admin to check the workspace's access.",
      };
    case 413:
      return {
        code: "anthropic_request_too_large",
        error:
          "Anthropic says this request is too large. Try a smaller change or use less context in the diff.",
      };
    case 429:
      return {
        code: "anthropic_limit",
        error:
          "Anthropic says this account reached a rate or spending limit. Check Usage and Limits at console.anthropic.com, then try again.",
      };
    default:
      return {
        code: "anthropic_unavailable",
        error: "Anthropic couldn't complete this request. Try again in a minute.",
      };
  }
}

/** Log only messages PR Hub owns. SDK errors can include request data and must stay out of this log. */
export function logAiProblem(
  problem: AiProblem,
  feature: string,
  context?: { repo: string; number: number },
): void {
  console.warn("ai_problem", { feature, repo: context?.repo, number: context?.number, ...problem });
}
