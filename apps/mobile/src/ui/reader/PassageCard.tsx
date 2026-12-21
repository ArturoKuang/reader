import { forwardRef, useImperativeHandle, useRef, useState, type ReactElement } from "react";
import { KeyboardAvoidingView, Platform, ScrollView, StyleSheet, View } from "react-native";
import type { CardAnchor } from "../../reader/bridge";
import { Unfold } from "../CardMotion";
import { cardPalette, tokens } from "../tokens";

export interface CardHandle {
  move: (anchor: CardAnchor | null) => void;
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
  // Keep the selected line fixed. Near a page edge prefer a fully usable scroll
  // area above it. Very short keyboard viewports get a bounded floating editor.
  const minimum = Math.min(contentHeight, 174);
  const side = below >= minimum ? "below" : above >= minimum ? "above" : "floating";
  const room = side === "below" ? below : side === "above" ? above : height - 2 * inset;
  const maxHeight = Math.max(1, Math.floor(Math.min(height * 0.86, room)));
  const cardHeight = Math.min(contentHeight, maxHeight);
  const top = side === "below" ? height - below - inset : side === "above" ? above + inset - cardHeight
    : Math.max(inset, height - cardHeight - inset);
  return { left, top, width: cardWidth, side, maxHeight, pointer: Math.max(18, Math.min(cardWidth - 30, x - left - 6)) };
}

/** Native overlays leave the searchable text, PDF geometry, and speech indexes untouched. */
export const PassageCard = forwardRef<CardHandle, {
  children: ReactElement | null;
  paper: string;
  kind: "note" | "word" | "tutor" | "page";
}>(function PassageCard({ children, paper, kind }, ref) {
  const open = children !== null;
  const [anchor, move] = useState<CardAnchor | null>(null);
  const [size, setSize] = useState({ width: 0, height: 0 });
  const frame = useRef<React.ComponentRef<typeof View>>(null);
  const [keyboardOffset, setKeyboardOffset] = useState(0);
  const [contentHeight, setHeight] = useState(240);
  const identity = kind + ":" + (children?.key ?? "");
  const [visible, setVisible] = useState({ kind, identity });
  // Let the last card finish closing. A new passage starts at the top of a fresh card.
  if (open && visible.identity !== identity) setVisible({ kind, identity });
  useImperativeHandle(ref, () => ({ move }), []);
  const colors = cardPalette(paper);
  const word = visible.kind === "word";
  const color = word ? colors.word : colors.note;
  const border = word ? colors.wordEdge : colors.noteEdge;
  const { left, top, width, maxHeight, side, pointer } = placeCard(size.width, size.height, visible.kind === "page" ? null : anchor, contentHeight);

  return (
    <KeyboardAvoidingView
      behavior={Platform.OS === "ios" ? "padding" : undefined}
      keyboardVerticalOffset={keyboardOffset}
      pointerEvents="box-none"
      style={styles.overlay}
    >
      <View
        ref={frame}
        pointerEvents="box-none"
        style={styles.frame}
        onLayout={({ nativeEvent: { layout } }) => {
          setSize({ width: layout.width, height: layout.height });
          // KeyboardAvoidingView uses window coordinates. The toolbar and Find bar
          // sit outside the viewer, so include their actual height on iOS.
          if (Platform.OS === "ios") frame.current?.measureInWindow((_, top) => setKeyboardOffset(top));
        }}
      >
        <Unfold key={visible.identity} open={open} style={{ position: "absolute", left, top: top - 8, width }}>
          {children ? (
            <View style={{ paddingVertical: 8 }}>
              <ScrollView
                style={[styles.card, { backgroundColor: color, borderColor: border, maxHeight }]}
                contentContainerStyle={styles.content}
                onContentSizeChange={(_, h) => setHeight(Math.ceil(h) + 2)}
                keyboardShouldPersistTaps="handled"
                nestedScrollEnabled
              >
                {children}
              </ScrollView>
              {side !== "floating" ? (
                <View pointerEvents="none" style={[
                  styles.pointer, side === "below" ? styles.fromTop : styles.fromBottom,
                  { left: pointer, backgroundColor: color, borderColor: border },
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
  card: { borderWidth: 1, borderRadius: tokens.radius.card, flexGrow: 0 },
  content: { paddingHorizontal: 15, paddingTop: 3, paddingBottom: 11 },
  pointer: { position: "absolute", width: 12, height: 12, borderLeftWidth: 1, borderTopWidth: 1 },
  fromTop: { top: 3, transform: [{ rotate: "45deg" }] },
  fromBottom: { bottom: 3, transform: [{ rotate: "225deg" }] },
});
