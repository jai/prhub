// The Agent SDK container's Durable Object (`agent-container.ts` calls it). Apart, so tests never load the runtime.
import { Container } from "@cloudflare/containers";
import type { StopParams } from "@cloudflare/containers";
import { containerFailureKind } from "./agent-container.ts";
import type { Env } from "./env.ts";

/** The container that runs the Agent SDK. Asleep after two idle minutes, so a quiet day costs nothing. */
export class AgentContainer extends Container<Env> {
  override defaultPort = 8080;
  override sleepAfter = "2m";

  constructor(ctx: DurableObjectState<{}>, env: Env) {
    super(ctx, env);
    this.envVars = { CLAUDE_CODE_OAUTH_TOKEN: env.CLAUDE_CODE_OAUTH_TOKEN ?? "" };
  }

  /** Mark container failures during alarms and starts. */
  override onError(error: unknown): void {
    console.error("agent_container_error", { kind: containerFailureKind(error) });
  }

  /** Each stop, and why: a sleep, a deploy's new code, or a crash (`exitCode`). */
  override onStop(params: StopParams): void {
    console.log("agent_container_stopped", params);
  }
}
