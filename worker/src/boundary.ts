/**
 * What crosses into the Worker, parsed once where it arrives: request bodies, and JSON read back from storage. Each
 * parser answers a typed value or null; a route answers a null with a 400, and a stored value that no longer parses is
 * treated as absent. Nothing past here takes a body's word for its shape.
 */
import { z } from "zod";
import { APNS_HOSTS, type ApnsHost } from "./apns.ts";
import type { AskInput } from "./ask-chat.ts";
import { ChangeRequestInfoSchema, isChangeRequestCheckKey } from "./change-request.ts";
import type { RowStatus } from "./github.ts";
import { type DeviceToken, parseRepoFullName, parseSha, type Sha } from "./ids.ts";
import { type AiJob, EFFORTS, SUPPORTED_MODELS } from "./models.ts";
import { MAX_KEY_LINE_ID } from "./reviewed-key-lines.ts";
import type { PullRequestStack } from "./stacks.ts";
import type { Ticket } from "./tickets.ts";
import { PULL_REQUEST_CHECKS, PULL_REQUEST_MERGE_STATES, PULL_REQUEST_REVIEWS } from "./vocab.ts";
import type { Write } from "./write-input.ts";

function parser<Out>(schema: z.ZodType<Out>): (input: unknown) => Out | null {
  return (input) => {
    const parsed = schema.safeParse(input);
    return parsed.success ? parsed.data : null;
  };
}

const SHA = z.string().transform((value, context) => {
  const sha = parseSha(value);
  if (!sha) {
    context.addIssue({ code: "custom", message: "not a commit" });
    return z.NEVER;
  }
  return sha;
});

const REPO = z.string().transform((value, context) => {
  const repo = parseRepoFullName(value);
  if (!repo) {
    context.addIssue({ code: "custom", message: "not owner/name" });
    return z.NEVER;
  }
  return repo;
});

/** A request's JSON body; null when it is not JSON, which a route answers with a 400 rather than a 500. */
export async function bodyOf(request: Request): Promise<{ value: unknown } | null> {
  try {
    return { value: await request.json() };
  } catch {
    return null;
  }
}

// --- Devices --------------------------------------------------------------------------------------------------------

/** Apple's token for one install. Anything else is refused with `invalid_device_token`. */
const DEVICE_TOKEN = /^[0-9a-fA-F]{2,200}$/;

export interface DeviceRegistration {
  token: DeviceToken;
  host: ApnsHost;
}

/** `POST /device/register`: `{token, host}`, the token lowercased. */
export const parseDeviceRegistration = parser<DeviceRegistration>(
  z.object({
    token: z
      .string()
      .regex(DEVICE_TOKEN)
      .transform((token) => token.toLowerCase() as DeviceToken),
    host: z.enum(APNS_HOSTS),
  }),
);

/** A sync names the rows it fetched by id, so a phone with every row changed sends a few hundred. */
const MAX_CHANGED = 2_000;

export interface DeviceEvent {
  kind: string;
  detail: { changed?: string[]; complete?: boolean } & Record<string, unknown>;
}

/** `POST /device/event`: a kind, and whatever the phone says about it. `changed` and `complete` are read, so typed. */
export const parseDeviceEvent = parser<DeviceEvent>(
  z
    .looseObject({
      kind: z.string().min(1).max(64),
      changed: z.array(z.string().max(300)).max(MAX_CHANGED).optional(),
      complete: z.boolean().optional(),
    })
    .transform(({ kind, ...detail }) => ({ kind, detail })),
);

// --- Writes and questions -------------------------------------------------------------------------------------------

const TEXT = z.string().min(1);
const SIDE = z.enum(["LEFT", "RIGHT"]);

const ReviewComment = z.object({ path: TEXT, line: z.number(), side: SIDE, body: TEXT });

/** GitHub's own limit is 50; a name is taken up to this, as an emoji is sent by its longer shortcode (`:rocket:`). */
const MAX_LABEL_NAME = 200;

function hasControlCharacter(text: string): boolean {
  for (let at = 0; at < text.length; at += 1) {
    const code = text.charCodeAt(at);
    if (code < 0x20 || code === 0x7f) {
      return true;
    }
  }
  return false;
}

/** A label's name, trimmed: 1 to 200 characters, none of them a control character. */
const LABEL_NAME = z
  .string()
  .transform((name) => name.trim())
  .pipe(z.string().min(1).max(MAX_LABEL_NAME))
  .refine((name) => !hasControlCharacter(name));

/** A GitHub user login (up to 39 chars, optional `[bot]`) or team slug (`slug` or `org/slug`), optional leading `@`. */
const REVIEWER_USER = /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?(?:\[bot\])?$/;
const REVIEWER_TEAM = /^(?:[A-Za-z0-9][A-Za-z0-9-]{0,38}\/)?[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$/;

function parseReviewerWrite(kind: "reviewer_add" | "reviewer_remove") {
  return z
    .object({
      kind: z.literal(kind),
      reviewer: z.string().transform((value) => value.trim().replace(/^@/, "")),
      team: z.boolean().default(false),
    })
    .refine(({ reviewer, team }) =>
      team ? REVIEWER_TEAM.test(reviewer) : REVIEWER_USER.test(reviewer),
    );
}

const WriteSchema = z.discriminatedUnion("kind", [
  z.object({ kind: z.literal("comment"), body: TEXT }),
  z
    .object({
      kind: z.literal("review"),
      event: z.enum(["APPROVE", "REQUEST_CHANGES", "COMMENT"]),
      body: z.string().default(""),
      commit: TEXT,
      comments: z.array(ReviewComment).default([]),
    })
    .refine(
      (review) => review.event === "APPROVE" || review.body !== "" || review.comments.length > 0,
    ),
  z.object({ kind: z.literal("resolve"), thread: TEXT, resolved: z.boolean() }),
  z.object({
    kind: z.literal("line"),
    body: TEXT,
    commit: TEXT,
    path: TEXT,
    line: z.number(),
    side: SIDE,
  }),
  z.object({ kind: z.literal("reply"), body: TEXT, thread: TEXT }),
  z.object({ kind: z.literal("viewed"), pullRequest: TEXT, path: TEXT, viewed: z.boolean() }),
  z.object({ kind: z.literal("update_branch"), commit: TEXT }),
  z.object({ kind: z.literal("remove_request") }),
  z.object({
    kind: z.literal("checkbox"),
    index: z.number().int(),
    checked: z.boolean(),
    task: z
      .string()
      .nullish()
      .transform((task) => task ?? null),
  }),
  z.object({
    kind: z.literal("edit_body"),
    body: z.string(),
    base: z
      .string()
      .nullish()
      .transform((base) => base ?? null),
  }),
  z.object({
    kind: z.literal("merge"),
    method: z.enum(["merge", "squash", "rebase"]),
    commit: TEXT,
  }),
  z.object({ kind: z.literal("label_add"), name: LABEL_NAME }),
  z.object({ kind: z.literal("label_remove"), name: LABEL_NAME }),
  parseReviewerWrite("reviewer_add"),
  parseReviewerWrite("reviewer_remove"),
  // A comment on a line names the line and its side; one on the whole file (`file`) names neither.
  z
    .object({
      kind: z.literal("pending_add"),
      pullRequest: TEXT,
      body: TEXT,
      path: TEXT,
      line: z
        .number()
        .int()
        .positive()
        .nullish()
        .transform((line) => line ?? null),
      side: SIDE.optional(),
      file: z.boolean().default(false),
    })
    .refine((add) =>
      add.file ? add.line === null && add.side === undefined : add.line !== null && add.side,
    )
    .transform((add) => ({ ...add, side: add.side ?? "RIGHT" })),
  z.object({ kind: z.literal("pending_reply"), thread: TEXT, body: TEXT }),
  z.object({ kind: z.literal("pending_edit"), comment: TEXT, body: TEXT }),
  z.object({ kind: z.literal("pending_delete"), comment: TEXT }),
  // No words are needed here: the review may already hold comments, and GitHub refuses one that says nothing.
  z.object({
    kind: z.literal("pending_submit"),
    event: z.enum(["APPROVE", "REQUEST_CHANGES", "COMMENT"]),
    body: z.string().default(""),
  }),
  z.object({ kind: z.literal("pending_discard") }),
]);

/** `POST /prs/{owner}/{repo}/{n}/write`: one of the writes the viewer can post. */
export const parseWrite = parser<Write>(WriteSchema);
export const parseApprovalStep = parser(
  z.enum(["open", "submit", "success", "failure", "dismiss"]),
);

const MAX_QUESTION = 4_000;

const AskAnchor = z.object({
  path: z.string(),
  line: z.number().int(),
  side: SIDE,
  code: z.string().optional(),
});

/** `POST /prs/{owner}/{repo}/{n}/ask`: the question, the head it is about, an optional line, and optional autoApprove flag. */
export const parseAskInput = parser<AskInput>(
  z.object({
    question: z
      .string()
      .max(MAX_QUESTION)
      .transform((question) => question.trim())
      .pipe(TEXT),
    head: SHA,
    // A line that can't be read leaves the question about the whole PR, as it always has.
    anchor: z
      .unknown()
      .optional()
      .transform((anchor) => AskAnchor.safeParse(anchor).data ?? null),
    autoApprove: z.boolean().optional(),
  }),
);

// --- Storage --------------------------------------------------------------------------------------------------------

const NULLABLE_TEXT = z.string().nullable();

const COMMON_STATUS = {
  author: NULLABLE_TEXT,
  checks: z.enum(PULL_REQUEST_CHECKS),
  review: z.enum(PULL_REQUEST_REVIEWS),
  merge: z.enum(PULL_REQUEST_MERGE_STATES),
  jaiReview: NULLABLE_TEXT,
  jaiReviewedAt: NULLABLE_TEXT,
  draft: z.boolean().optional(),
  latestReviewAt: NULLABLE_TEXT.optional(),
  approvalsOnHead: z.number().int().nonnegative().optional(),
  // Only on a bot's PR with someone behind it (`rowPeopleOf`).
  requestedBy: z
    .object({
      login: NULLABLE_TEXT,
      name: NULLABLE_TEXT,
      avatarUrl: NULLABLE_TEXT,
      source: z.enum(["co_author", "body", "linear", "assignee"]),
    })
    .optional(),
  agent: z.object({ name: z.string(), avatarUrl: NULLABLE_TEXT }).optional(),
  /** Present when the viewer has a standing `CHANGES_REQUESTED` review on an open PR. */
  changeRequest: ChangeRequestInfoSchema.optional(),
};

/**
 * The status a row was stored with, in today's shape (`ROW_SHAPE`). A request and due time are kept on the review list alone; one a
 * row on another list was stored with, as all were before, is dropped.
 */
const RowStatusSchema = z.discriminatedUnion("list", [
  z.object({
    list: z.literal("review"),
    ...COMMON_STATUS,
    requestedAt: NULLABLE_TEXT,
    reviewDueAt: NULLABLE_TEXT,
  }),
  z.object({ list: z.literal("reviewed"), ...COMMON_STATUS }),
  z.object({ list: z.literal("mine"), ...COMMON_STATUS }),
  z.object({ list: z.literal("merged"), ...COMMON_STATUS, mergedAt: NULLABLE_TEXT }),
]);

/**
 * A row's stored status (`pull_requests.status`), or null when it is not in today's shape: one kept before a `ROW_SHAPE`
 * bump is served as no status, which the app already shows, until the alarm reads the PR again.
 */
export function parseRowStatus(stored: string | null): RowStatus | null {
  if (stored === null) {
    return null;
  }
  try {
    return parser<RowStatus>(RowStatusSchema)(JSON.parse(stored));
  } catch {
    return null;
  }
}

const TicketSchema = z.object({
  key: z.string(),
  url: NULLABLE_TEXT,
  title: NULLABLE_TEXT,
  state: NULLABLE_TEXT,
  state_type: NULLABLE_TEXT,
  state_color: NULLABLE_TEXT,
  // Stored before Linear's assignee was asked for: no one, until the key is checked again within the hour.
  assignee: NULLABLE_TEXT.default(null),
  // Stored before Linear's avatars and delegate were asked for: none, until the key is checked again within the hour.
  assignee_avatar: NULLABLE_TEXT.default(null),
  delegate: NULLABLE_TEXT.default(null),
  delegate_avatar: NULLABLE_TEXT.default(null),
  // Stored before Linear's labels were asked for: empty, until the key is checked again.
  labels: z.array(z.string()).default([]),
  found: z.boolean().nullable(),
});

/** A Linear ticket the index stored (a row's `ticket`, `tickets.ticket`); null for none, or for one that won't parse. */
export function parseStoredTicket(stored: string | null): Ticket | null {
  if (stored === null) {
    return null;
  }
  try {
    return parser<Ticket>(TicketSchema)(JSON.parse(stored));
  } catch {
    return null;
  }
}

/** The tickets the index stored for a row (`tickets`); empty for none, or for a list that won't parse. */
export function parseStoredTickets(stored: string | null): Ticket[] {
  if (stored === null) {
    return [];
  }
  try {
    return parser<Ticket[]>(z.array(TicketSchema))(JSON.parse(stored)) ?? [];
  } catch {
    return [];
  }
}

const StackSchema = z
  .object({
    id: z.string().min(1),
    position: z.number().int().positive(),
    total: z.number().int().min(2),
  })
  .refine((stack) => stack.position <= stack.total);

/** The stack metadata the index stored for a row (`pull_requests.stack`); null for none, or for one that won't parse. */
export function parseStoredStack(stored: string | null): PullRequestStack | null {
  if (stored === null) {
    return null;
  }
  try {
    return parser<PullRequestStack>(StackSchema)(JSON.parse(stored));
  } catch {
    return null;
  }
}

const MODEL_CHOICE = z.object({ model: z.enum(SUPPORTED_MODELS), effort: z.enum(EFFORTS) });

const AiJobSchema = z.discriminatedUnion("kind", [
  z.object({
    kind: z.literal("key_lines"),
    repo: REPO,
    number: z.number().int().positive(),
    head: SHA,
    context: z.number().int(),
    choice: MODEL_CHOICE.optional(),
  }),
  z.object({
    kind: z.literal("rewrite"),
    repo: REPO,
    number: z.number().int().positive(),
    head: SHA,
    context: z.number().int(),
    choice: MODEL_CHOICE.optional(),
  }),
  z.object({
    kind: z.literal("change_request_check"),
    repo: REPO,
    number: z.number().int().positive(),
    head: SHA,
    checkKey: z.string().refine(isChangeRequestCheckKey, "invalid change-request check key"),
    requestedChangesAt: NULLABLE_TEXT,
    reRequestedAt: NULLABLE_TEXT,
    choice: MODEL_CHOICE.optional(),
  }),
]);

/** A queued AI job read back from `AiJobs`; null when it is not one, and then it is dropped. */
export function parseAiJob(stored: string): AiJob | null {
  try {
    return parser<AiJob>(AiJobSchema)(JSON.parse(stored));
  } catch {
    return null;
  }
}

// --- Reviewed key lines (reviewed-key-lines.ts) ---------------------------------------------------------------------

export interface KeyLineMark {
  head: Sha;
  line: string;
  reviewed: boolean;
}

/** `POST /prs/{owner}/{repo}/{n}/key-lines-reviewed`: one key line, by its id, checked off at a head or back on. */
export const parseKeyLineMark = parser<KeyLineMark>(
  z.object({
    head: SHA,
    line: z.string().min(1).max(MAX_KEY_LINE_ID),
    reviewed: z.boolean(),
  }),
);

// --- Hosted sign-in (hosted.ts, account.ts) -------------------------------------------------------------------------

/** What GitHub's token endpoint answers with a pair: `expires_in` and the refresh token are absent when tokens never expire. */
export interface TokenGrant {
  access_token: string;
  expires_in: number | null;
  refresh_token: string | null;
  refresh_token_expires_in: number | null;
}

/** GitHub's token endpoint, which answers `200` with `{error}` as often as with tokens. */
export const parseTokenGrant = parser<TokenGrant>(
  z.object({
    access_token: z.string().min(1).max(512),
    expires_in: z
      .number()
      .int()
      .positive()
      .nullish()
      .transform((value) => value ?? null),
    refresh_token: z
      .string()
      .min(1)
      .max(512)
      .nullish()
      .transform((value) => value ?? null),
    refresh_token_expires_in: z
      .number()
      .int()
      .positive()
      .nullish()
      .transform((value) => value ?? null),
  }),
);

/** `{error}` from the token endpoint: `bad_refresh_token`, `bad_verification_code`, `incorrect_client_credentials`… */
export const parseOAuthError = parser<{ error: string }>(
  z.object({ error: z.string().min(1).max(100) }),
);

export interface GitHubUser {
  id: number;
  login: string;
}

/** `GET /user`: the id names the person for good; the login can change. */
export const parseGitHubUser = parser<GitHubUser>(
  z.object({
    id: z.number().int().positive().max(Number.MAX_SAFE_INTEGER),
    login: z.string().regex(/^[A-Za-z0-9-]{1,39}$/),
  }),
);

/** `POST /auth/github/finish`: the one-time code from the callback, and the PKCE verifier the app made. */
export const parseFinishInput = parser<{ code: string; code_verifier: string }>(
  z.object({
    code: z.string().min(1).max(200),
    code_verifier: z.string().regex(/^[A-Za-z0-9._~-]{43,128}$/),
  }),
);

/** A webhook delivery that names a person: `github_app_authorization` names who revoked the App. */
export const parseSender = parser<{ action: string | null; sender: { id: number } }>(
  z.object({
    action: z
      .string()
      .nullish()
      .transform((value) => value ?? null),
    sender: z.object({ id: z.number().int().positive().max(Number.MAX_SAFE_INTEGER) }),
  }),
);
