/** What a reader screen sent to its page, read back from the scripts a test's web view collected. */
import type { HostToViewer } from "../../reader/bridge";
import type { HelpBlock, HelpView } from "../../shared/helpView";

export function sentMessages(scripts: readonly string[]): HostToViewer[] {
  return scripts.flatMap((script) => {
    const json = /window\.__hostMessage\((".*")\);/.exec(script)?.[1];
    return json ? [JSON.parse(JSON.parse(json) as string) as HostToViewer] : [];
  });
}

/** The help card as the page last drew it. Null when it was taken down. */
export function shownHelp(scripts: readonly string[]): HelpView | null {
  const help = sentMessages(scripts).filter((message) => message.type === "help").pop();
  return help?.type === "help" ? help.view : null;
}

export function helpBlock<K extends HelpBlock["kind"]>(view: HelpView | null, kind: K): Extract<HelpBlock, { kind: K }> | undefined {
  return view?.blocks.find((block): block is Extract<HelpBlock, { kind: K }> => block.kind === kind);
}

/** The labels of every button on the card, then of its menu. */
export function helpLabels(view: HelpView | null): string[] {
  const actions = helpBlock(view, "actions");
  return [actions?.primary, ...(actions?.quiet ?? []), ...(actions?.menu?.rows ?? [])].flatMap((button) => (button ? [button.label] : []));
}
