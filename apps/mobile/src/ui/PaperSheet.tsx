import {
  createContext, useCallback, useContext, useLayoutEffect, useRef, useState, useSyncExternalStore,
  type ComponentRef, type ReactNode, type Ref,
} from "react";
import {
  Animated, Easing, Keyboard, KeyboardAvoidingView, Modal, Pressable, ScrollView, StyleSheet, Text, View,
  useWindowDimensions, type GestureResponderEvent,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { homeKind } from "./homeLayout";
import { PaperAction, typeRamp } from "./Paper";
import { ThemeContext, useTheme } from "./ThemeContext";
import { sheetPalette } from "./tokens";

/** An iPad has room to leave the page beside a sheet. */
const beside = homeKind === "ipad";
const DRAG_TO_CLOSE = 90;
const FLICK = 0.7; // Points in a millisecond.

function watchKeyboard(refresh: () => void) {
  const show = Keyboard.addListener("keyboardDidShow", refresh);
  const hide = Keyboard.addListener("keyboardDidHide", refresh);
  return () => { show.remove(); hide.remove(); };
}

function KeyboardDismissal() {
  const visible = useSyncExternalStore(watchKeyboard, () => Keyboard.isVisible(), () => false);
  return visible ? <PaperAction label="Dismiss handle" icon="down" iconOnly onPress={() => Keyboard.dismiss()} /> : null;
}

interface Stage {
  open: boolean;
  /** How far the sheet still is from its place. */
  offset: Animated.Value;
  /** True when a sheet was already up, so the next one takes its place without rising again. */
  rise: () => boolean;
  gone: () => void;
}
const StageContext = createContext<Stage | null>(null);

/** The floor sheets rise from. What the last one showed stays on it while it leaves. */
export function SheetStage({ children, onGone }: { children: ReactNode; onGone?: () => void }) {
  const open = Boolean(children);
  const [kept, setKept] = useState<ReactNode>(null);
  if (open && kept !== children) setKept(children);
  const [offset] = useState(() => new Animated.Value(0));
  const up = useRef(false);
  const rise = useCallback(() => {
    const was = up.current;
    up.current = true;
    return was;
  }, []);
  const gone = useCallback(() => {
    up.current = false;
    setKept(null);
    onGone?.();
  }, [onGone]);
  if (!open && !kept) return null;
  return (
    <StageContext.Provider value={{ open, offset, rise, gone }}>
      <KeyboardAvoidingView behavior="padding" pointerEvents={open ? "auto" : "none"} accessibilityViewIsModal
        accessibilityElementsHidden={!open} importantForAccessibility={open ? "auto" : "no-hide-descendants"}
        style={[StyleSheet.absoluteFill, styles.stage]}>
        {/* The keyboard only moves what is laid out inside. */}
        <View style={styles.floor}>{open ? children : kept}</View>
      </KeyboardAvoidingView>
    </StageContext.Provider>
  );
}

interface SheetProps {
  name: "sync" | "update" | "page-note" | "note-peek" | "connect" | "nav" | "appearance" | "notes";
  title: string;
  visible?: boolean;
  busy?: boolean;
  onClose: () => void;
  /** Buttons beside the title. */
  actions?: ReactNode;
  /** Stays above what scrolls. */
  head?: ReactNode;
  /** Stays below it. */
  footer?: ReactNode;
  /** Leaves half of the page in view, to see what a choice does to it. */
  half?: boolean;
  scrollRef?: Ref<ComponentRef<typeof ScrollView>>;
  children: ReactNode;
}

/** A sheet over the app, or on the stage it is drawn on. */
export function PaperSheet({ visible = true, ...sheet }: SheetProps) {
  const stage = useContext(StageContext);
  const [present, setPresent] = useState(visible);
  if (visible && !present) setPresent(true);
  const leave = useCallback(() => setPresent(false), []);
  if (stage) return <Sheet {...sheet} stage={stage} />;
  return (
    <Modal transparent statusBarTranslucent navigationBarTranslucent animationType="none" visible={present}
      onRequestClose={sheet.busy ? undefined : sheet.onClose}>
      <SheetStage onGone={leave}>{visible ? <StagedSheet {...sheet} /> : null}</SheetStage>
    </Modal>
  );
}

function StagedSheet(sheet: SheetProps) {
  const stage = useContext(StageContext);
  return stage ? <Sheet {...sheet} stage={stage} /> : null;
}

function Sheet({ name, title, busy = false, onClose, actions, head, footer, half, scrollRef, children, stage }: SheetProps & { stage: Stage }) {
  const theme = useTheme();
  const { reducedMotion } = theme;
  const palette = sheetPalette(theme.palette);
  const insets = useSafeAreaInsets();
  const window = useWindowDimensions();
  const { open, offset, rise, gone } = stage;
  const [size, setSize] = useState(0);
  const measured = size > 0;
  const far = size || (beside ? window.width : window.height);
  const drag = useRef({ from: 0, at: 0, when: 0, speed: 0 });

  const settle = useCallback((to: number, duration: number, then?: () => void) => {
    const motion = Animated.timing(offset, { toValue: to, duration, easing: Easing.bezier(0.22, 0.75, 0.2, 1), useNativeDriver: true });
    motion.start(({ finished }) => { if (finished) then?.(); });
    return motion;
  }, [offset]);

  useLayoutEffect(() => {
    if (reducedMotion || (!open && !measured)) {
      offset.setValue(0);
      if (open) rise();
      else gone();
      return;
    }
    if (open) {
      if (!measured || rise()) return;
      offset.setValue(far);
    }
    const motion = open ? settle(0, 380) : settle(far, 260, gone);
    return () => motion.stop();
    // Growing or shrinking later leaves the sheet where it is.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, measured, reducedMotion]);

  const place = ({ nativeEvent }: GestureResponderEvent) => (beside ? nativeEvent.pageX : nativeEvent.pageY);
  function grab(event: GestureResponderEvent) {
    offset.stopAnimation();
    drag.current = { from: place(event), at: place(event), when: event.nativeEvent.timestamp, speed: 0 };
  }
  function pull(event: GestureResponderEvent) {
    const { at, when, from } = drag.current;
    const [now, time] = [place(event), event.nativeEvent.timestamp];
    drag.current = { from, at: now, when: time, speed: time > when ? (now - at) / (time - when) : drag.current.speed };
    offset.setValue(Math.max(0, now - from));
  }
  function release() {
    const { from, at, speed } = drag.current;
    if (!busy && (at - from > DRAG_TO_CLOSE || (at > from && speed > FLICK))) onClose();
    else settle(0, 220);
  }

  const hidden = !measured && !reducedMotion && open;
  return (
    <ThemeContext.Provider value={{ ...theme, palette }}>
    <View style={[styles.root, beside && styles.rootBeside, { paddingTop: insets.top + (beside ? 10 : 24), paddingBottom: beside ? 18 : 0 }]}>
      <Animated.View style={[StyleSheet.absoluteFill, beside || half ? null : { backgroundColor: palette.scrim },
        { opacity: hidden ? 0 : offset.interpolate({ inputRange: [0, far], outputRange: [1, 0], extrapolate: "clamp" }) }]}>
        <Pressable accessibilityRole="button" accessibilityLabel={`Dismiss ${name} sheet`} testID={`${name}-sheet-backdrop`}
          disabled={busy} onPress={onClose} style={StyleSheet.absoluteFill} />
      </Animated.View>
      <Animated.View testID={`${name}-sheet`} accessibilityLabel={`${name} sheet`} onAccessibilityEscape={busy ? undefined : onClose}
        onLayout={({ nativeEvent: { layout } }) => setSize(beside ? layout.width + 24 : layout.height)}
        style={[styles.sheet, beside ? styles.sheetBeside : { maxHeight: half ? "56%" : "88%" }, {
          backgroundColor: palette.paper, opacity: hidden ? 0 : 1,
          transform: [beside ? { translateX: offset } : { translateY: offset }],
        }]}>
        <View onStartShouldSetResponder={() => true} onMoveShouldSetResponder={() => true} onResponderTerminationRequest={() => false}
          onResponderGrant={grab} onResponderMove={pull} onResponderRelease={release} onResponderTerminate={release}>
          {beside ? <View style={styles.top} /> : <View style={styles.grabber}><View style={[styles.grip, { backgroundColor: palette.grip }]} /></View>}
          <View style={styles.header}>
            <Text accessibilityRole="header" accessibilityLiveRegion="polite" testID={`${name}-sheet-headline`}
              style={[styles.heading, { color: palette.ink }]}>{title}</Text>
            {name === "sync" && open ? <KeyboardDismissal /> : null}
            {actions}
            <PaperAction label={`Close ${name} sheet`} icon="close" iconOnly disabled={busy} onPress={onClose} testID={`${name}-sheet-close`} />
          </View>
        </View>
        {head ? <View style={styles.head}>{head}</View> : null}
        <ScrollView ref={scrollRef} testID={`${name}-sheet-content`} keyboardShouldPersistTaps="handled" keyboardDismissMode="on-drag" style={styles.scroll}
          contentContainerStyle={[styles.content, { paddingBottom: footer ? 12 : (beside ? 0 : insets.bottom) + 22 }]}>
          {children}
        </ScrollView>
        {footer ? <View style={[styles.footer, { paddingBottom: (beside ? 0 : insets.bottom) + 14 }]}>{footer}</View> : null}
      </Animated.View>
    </View>
    </ThemeContext.Provider>
  );
}

const styles = StyleSheet.create({
  stage: { zIndex: 30, elevation: 30 },
  floor: { flex: 1 },
  root: { flex: 1, justifyContent: "flex-end", alignItems: "center" },
  rootBeside: { justifyContent: "flex-start", alignItems: "flex-end", paddingRight: 14 },
  sheet: {
    width: "100%", maxWidth: 640, borderTopLeftRadius: 28, borderTopRightRadius: 28,
    shadowColor: "#000000", shadowOpacity: 0.2, shadowRadius: 30, shadowOffset: { width: 0, height: -6 }, elevation: 24,
  },
  sheetBeside: {
    width: "60%", maxWidth: 430, maxHeight: "100%", borderRadius: 28,
    shadowOpacity: 0.18, shadowOffset: { width: 0, height: 10 },
  },
  top: { height: 12 },
  grabber: { height: 22, alignItems: "center", justifyContent: "center" },
  grip: { width: 36, height: 5, borderRadius: 3 },
  header: { flexDirection: "row", alignItems: "center", minHeight: 46, paddingLeft: 22, paddingRight: 10, paddingBottom: 4 },
  heading: { ...typeRamp.title, flex: 1 },
  head: { paddingHorizontal: 22, paddingBottom: 8, gap: 10 },
  scroll: { flexGrow: 0, flexShrink: 1 },
  content: { paddingHorizontal: 22, paddingTop: 6, gap: 9 },
  footer: { paddingHorizontal: 22, paddingTop: 10 },
});
