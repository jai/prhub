import { type Env, githubLogin } from "./env.ts";

/** Feedback, to the FeedbackKit Worker: as this app and the person this Worker acts for, whom it has checked. */
export async function featureKitRoute(
  pathname: string,
  request: Request,
  env: Env,
): Promise<Response> {
  try {
    // The public URL even through the binding: FeedbackKit links issue screenshots to the origin it was asked at.
    // Through the binding the host is only a name; FeedbackKit links screenshots to its own PUBLIC_URL.
    const base = env.FEEDBACKKIT
      ? "https://featurekit"
      : (env.FEEDBACKKIT_URL ?? "").replace(/\/$/, "");
    const send = env.FEEDBACKKIT ? env.FEEDBACKKIT.fetch.bind(env.FEEDBACKKIT) : fetch;
    const answer = await send(`${base}${pathname}`, {
      method: request.method,
      headers: {
        Authorization: `Bearer ${env.FEEDBACKKIT_TOKEN}`,
        "Content-Type": "application/json",
        "X-FeedbackKit-App": env.FEEDBACKKIT_APP!,
        "X-FeedbackKit-Login": await githubLogin(env),
      },
      // A POST's message and a PATCH's new name (Rename…) go on; a GET and a DELETE carry none.
      body:
        request.method === "POST" || request.method === "PATCH" ? await request.text() : undefined,
    });
    if (!(answer.headers.get("Content-Type") ?? "").includes("json")) {
      // Not FeedbackKit's answer (a Cloudflare error page): say so, never as the app's own 404.
      console.error("featurekit answered", answer.status, (await answer.text()).slice(0, 200));
      return Response.json({ error: "Feedback can't be reached. Try again." }, { status: 502 });
    }
    return new Response(answer.body, {
      status: answer.status,
      headers: { "Content-Type": "application/json" },
    });
  } catch (error) {
    console.error("featurekit unreachable", error);
    return Response.json({ error: "Feedback can't be reached. Try again." }, { status: 502 });
  }
}
