import { createContext, forwardRef, useContext, useEffect, useImperativeHandle, useLayoutEffect, useRef, useState, type ReactElement } from "react";
import { KeyboardAvoidingView, Platform, Pressable, ScrollView, StyleSheet, View } from "react-native";
import type { CardAnchor } from "../../reader/bridge";
import { Unfold, useReducedMotion } from "../CardMotion";
import { Icon } from "../Icon";
import { layout } from "../Paper";
import { cardPalette } from "../tokens";

// The inner disclosure knows its full height before the first animated frame.
// Let the next paragraph move with it, without repainting the book on every tick.
const Expansion = createContext<((height: number) => void) | undefined>(undefined);

export function CardDetails({ open, children }: { open: boolean; children: ReactElement }) {
  const expand = useContext(Expansion);
  const measured = useRef(false);
  useLayoutEffect(() => { if (!open) measured.current = false; }, [open]);
  return (
    <Unfold open={open}>
      <View onLayout={({ nativeEvent: { layout } }) => {
        if (!open || measured.current || layout.height <= 0) return;
        measured.current = true;
        expand?.(Math.ceil(layout.height));
      }}>{children}</View>
    </Unfold>
  );
}

export interface CardHandle {
  move: (anchor: CardAnchor | null) => void;
}

export function CardDisclosure({ testID, label, color, expanded, onPress }: {
  testID: string; label: string; color: string; expanded: boolean; onPress: () => void;
}) {
  return (
    <Pressable testID={testID} accessibilityRole="button" accessibilityLabel={label}
      accessibilityState={{ expanded }} onPress={onPress} style={styles.disclosure}>
      <Icon name={expanded ? "up" : "more"} color={color} size={19} />
    </Pressable>
  );
}

export function placeCard(width: number, height: number, anchor: CardAnchor | null, contentHeight: number) {
  const inset = 10;
  // Match the reading margin while retaining room for all six 44 pt swatches.
  const margin = Math.max(inset, Math.min(28, (width - 300) / 3));
  const cardWidth = Math.max(1, Math.min(width - 2 * margin, 520));
  const x = (anchor?.x ?? 0.5) * width;
  const left = Math.max(margin, Math.min(width - cardWidth - margin, x - cardWidth / 2));
  const below = anchor ? height * (1 - anchor.bottom) - 2 * inset : 0;
  const above = anchor ? height * anchor.top - 2 * inset : 0;
  // Inline anchors refer to the bottom of the paragraph. An upward pointer
  // there would cover that paragraph, so float instead on a short viewport.
  const minimum = Math.min(contentHeight, 150);
  const side = below >= minimum ? "below" : !anchor?.inline && above >= minimum ? "above" : "floating";
  const room = side === "below" ? below : side === "above" ? above : height - 2 * inset;
  const limit = side === "below" && anchor?.inline ? Math.min(420, height * 0.65) : height * 0.86;
  const maxHeight = Math.max(1, Math.floor(Math.min(limit, room)));
  const cardHeight = Math.min(contentHeight, maxHeight);
  const top = side === "below" ? height - below - inset : side === "above" ? above + inset - cardHeight
    : Math.max(inset, height - cardHeight - inset);
  return { left, top, width: cardWidth, side, maxHeight, pointer: Math.max(18, Math.min(cardWidth - 31, x - left - 6.5)) };
}

// Only request space for a measured, visible card. Repositioning a card while
// scrolling must not keep rewriting the document's layout or changing its index.
function useParagraphSpace(report: ((height: number) => void) | undefined, height: number | null, identity: string) {
  const reduced = useReducedMotion();
  const callback = useRef(report);
  const last = useRef({ height: 0, identity: "" });
  useLayoutEffect(() => { callback.current = report; }, [report]);
  const attached = !!report;
  useEffect(() => {
    if (!attached || height === null) return;
    function publish(next: number) {
      callback.current?.(next);
      last.current = { height: next, identity };
    }
    // A disclosure changes the ScrollView size on every frame. Ask the viewer
    // for the final size once, while keeping first open and close synchronous.
    if (!reduced && height && last.current.height && last.current.identity === identity) {
      const timer = setTimeout(() => publish(height), 65);
      return () => clearTimeout(timer);
    }
    publish(height);
  }, [attached, height, identity, reduced]);
  useEffect(() => () => { if (last.current.height) callback.current?.(0); }, []);
  return (extra: number, limit: number) => {
    const previous = last.current;
    if (reduced || !previous.height || previous.identity !== identity) return;
    const next = Math.min(limit, previous.height + extra);
    if (next <= previous.height) return;
    callback.current?.(next);
    last.current = { height: next, identity };
  };
}

/** Native content keeps edit controls, speech and reading indexes independent of the book DOM. */
export const PassageCard = forwardRef<CardHandle, {
  children: ReactElement | null;
  paper: string;
  kind: "note" | "word" | "tutor" | "page";
  onReserveSpace?: (height: number) => void;
}>(function PassageCard({ children, paper, kind, onReserveSpace }, ref) {
  const open = children !== null;
  const [anchor, move] = useState<CardAnchor | null>(null);
  const [size, setSize] = useState({ width: 0, height: 0 });
  const frame = useRef<React.ComponentRef<typeof View>>(null);
  const [keyboardOffset, setKeyboardOffset] = useState(0);
  const [measured, setMeasured] = useState({ identity: "", height: 0 });
  const identity = kind + ":" + (children?.key ?? "");
  const [visible, setVisible] = useState({ kind, identity });
  // Let the last card finish closing. A new passage starts with a fresh scroll position.
  if (open && visible.identity !== identity) setVisible({ kind, identity });
  useImperativeHandle(ref, () => ({ move }), []);
  const colors = cardPalette(paper);
  const word = visible.kind === "word";
  const backgroundColor = word ? colors.word : colors.note;
  const borderColor = word ? colors.wordEdge : colors.noteEdge;
  const target = visible.kind === "page" ? null : anchor;
  const measuredHere = measured.identity === visible.identity && measured.height > 0;
  const contentHeight = measuredHere ? measured.height : 160;
  const { left, top, width, maxHeight, side, pointer } = placeCard(size.width, size.height, target, contentHeight);
  const height = Math.min(contentHeight, maxHeight);
  const reserve = open && !measuredHere ? null : open && target?.inline && side === "below" ? height + 24 : 0;
  const expand = useParagraphSpace(onReserveSpace, reserve, visible.identity);
  const edge = side === "above" ? { bottom: size.height - top - height - 9 } : { top: top - 9 };

  return (
    <KeyboardAvoidingView
      behavior={Platform.OS === "ios" ? "padding" : undefined}
      keyboardVerticalOffset={keyboardOffset}
      pointerEvents="box-none"
      style={styles.overlay}
    >
      <View
        ref={frame}
        testID="passage-card-frame"
        pointerEvents="box-none"
        style={styles.frame}
        onLayout={({ nativeEvent: { layout } }) => {
          setSize({ width: layout.width, height: layout.height });
          if (Platform.OS === "ios") frame.current?.measureInWindow?.((_, top) => setKeyboardOffset(top));
        }}
      >
        <Unfold key={visible.identity} open={open} origin={side === "above" ? "bottom" : "top"}
          style={{ position: "absolute", left: left - 6, width: width + 12, ...edge }}>
          {children ? (
            <View style={styles.sleeve}>
              <View style={[styles.card, { backgroundColor, borderColor }]}>
                <ScrollView
                  testID="passage-card-scroll"
                  style={{ maxHeight: Math.max(1, maxHeight - layout.hairline * 2), flexGrow: 0 }}
                  contentContainerStyle={styles.content}
                  onContentSizeChange={(_, h) => {
                    if (h > 0) setMeasured({ identity, height: Math.ceil(h + 2 * layout.hairline) });
                  }}
                  keyboardShouldPersistTaps="handled"
                  alwaysBounceVertical={false}
                  nestedScrollEnabled
                >
                  <Expansion.Provider value={(extra) => expand(extra, maxHeight + 24)}>
                    {children}
                  </Expansion.Provider>
                </ScrollView>
              </View>
              {side !== "floating" ? (
                <View pointerEvents="none" style={[
                  styles.pointer, side === "below" ? styles.fromTop : styles.fromBottom,
                  { left: pointer + 6, backgroundColor, borderColor },
                ]} />
              ) : null}
            </View>
          ) : null}
        </Unfold>
      </View>
    </KeyboardAvoidingView>
  );
});

const styles = StyleSheet.create({
  overlay: { ...StyleSheet.absoluteFill, zIndex: 20 },
  frame: { flex: 1 },
  sleeve: { paddingVertical: 9, paddingHorizontal: 6 },
  card: {
    borderWidth: layout.hairline, borderRadius: layout.radius + 1,
    shadowColor: "#16221E", shadowOffset: { width: 0, height: 3 }, shadowOpacity: 0.065, shadowRadius: 4,
  },
  content: { paddingHorizontal: layout.inset, paddingTop: 3, paddingBottom: 13 },
  pointer: {
    position: "absolute", width: 13, height: 13, borderTopLeftRadius: 3,
    borderLeftWidth: layout.hairline, borderTopWidth: layout.hairline,
  },
  fromTop: { top: 3, transform: [{ rotate: "45deg" }] },
  fromBottom: { bottom: 3, transform: [{ rotate: "225deg" }] },
  disclosure: { minHeight: layout.target, minWidth: layout.target, justifyContent: "center", alignItems: "center" },
});
