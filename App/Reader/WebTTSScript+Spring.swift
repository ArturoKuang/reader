import Foundation
import ReaderCore

/// The follow-scroll glide for EPUB and Markdown Read Aloud, and the gestures that end it.
///
/// Spliced into `WebTTSScript.body` in place of `TTS_SCROLL_SPRING`, so it shares that
/// closure: it calls `userScrolled`, and `reveal` calls `glideTo` and `stopSpring`.
extension WebTTSScript {
    /// Eye-level follow and spring parameters, taken from `ReaderCore` so both sides agree.
    private struct FollowConfig: Encodable {
        let eyeLevelFraction = TTSFollowPlanner.eyeLevelFraction
        let minTopMargin = TTSFollowPlanner.minTopMargin
        let settleTolerance = TTSFollowPlanner.settleTolerance
        let sameLineOverlapFactor = TTSFollowLine.sameLineOverlapFactor
        let followOmega = TTSScrollSpring.followOmega
        let recenterOmega = TTSScrollSpring.recenterOmega
        let maxAnimatedViewportMultiple = TTSScrollSpring.maxAnimatedViewportMultiple
        let minAnimatedJumpFloor = TTSScrollSpring.minAnimatedJumpFloor
        let positionTolerance = TTSScrollSpring.positionTolerance
        let velocityTolerance = TTSScrollSpring.velocityTolerance
        let minStepDT = TTSScrollSpring.minStepDT
        let maxStepDT = TTSScrollSpring.maxStepDT
    }

    static var springSource: String {
        let configData = (try? JSONEncoder().encode(FollowConfig())) ?? Data("{}".utf8)
        return springBody.replacingOccurrences(of: "const FOLLOW = TTS_FOLLOW_CONFIG;", with: "const FOLLOW = " + String(decoding: configData, as: UTF8.self) + ";")
    }

    private static let springBody = #"""
      // Mirrors TTSFollowPlanner and TTSScrollSpring in ReaderCore: words on the same line
      // stay completely still; each new line glides smoothly to the upper-third eye-level
      // anchor of the unobstructed reading area via a velocity-continuous critically-damped spring.
      // Only the vertical position glides. A new column or a wide page's sideways move is a
      // page turn, applied on the first frame.
      const FOLLOW = TTS_FOLLOW_CONFIG;
      let scrollSpring = null;

      function stopSpring() {
        if (!scrollSpring) return;
        if (scrollSpring.rafId) cancelAnimationFrame(scrollSpring.rafId);
        scrollSpring = null;
      }

      // The viewport is where the spring last put it, on both axes.
      const springOwnsViewport = s => Math.abs(window.scrollY - s.expectedY) <= 2.5 && Math.abs(window.scrollX - s.expectedX) <= 2.5;

      function stepSpring(now) {
        const s = scrollSpring;
        if (!s) return;
        s.rafId = 0;
        // Text must not move underneath a held mouse button.
        if (window.__readerTTSPointerDown) { stopSpring(); return; }
        // Something external moved the viewport (e.g. scrollbar drag): stop and yield to the reader.
        if (!springOwnsViewport(s)) {
          stopSpring();
          window.__readerTTSProgrammaticUntil = 0;
          userScrolled();
          return;
        }
        const dt = Math.min(Math.max((now - s.lastTime) / 1000, FOLLOW.minStepDT), FOLLOW.maxStepDT);
        s.lastTime = now;
        const displacement = s.pos - s.target;
        const decay = Math.exp(-s.omega * dt);
        const combined = s.vel + s.omega * displacement;
        const nextPos = s.target + decay * (displacement + combined * dt);
        const nextVel = decay * (s.vel - s.omega * combined * dt);
        const settled = Math.abs(nextPos - s.target) <= FOLLOW.positionTolerance
          && Math.abs(nextVel) <= FOLLOW.velocityTolerance;
        s.pos = settled ? s.target : nextPos;
        s.vel = settled ? 0 : nextVel;
        window.__readerTTSProgrammaticUntil = performance.now() + 180;
        window.scrollTo({ top: s.pos, left: s.left, behavior: "auto" });
        s.expectedY = window.scrollY;
        s.expectedX = window.scrollX;
        if (settled) {
          scrollSpring = null;
        } else {
          s.rafId = requestAnimationFrame(stepSpring);
        }
      }

      function glideTo(top, left, intent, smooth, height) {
        const current = window.scrollY;
        const reduceMotion = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
        const maxJump = Math.max(height * FOLLOW.maxAnimatedViewportMultiple, FOLLOW.minAnimatedJumpFloor);
        const shouldGlide = smooth && !reduceMotion && !window.__readerTTSPointerDown && Math.abs(top - current) <= maxJump;
        if (!shouldGlide) {
          stopSpring();
          window.__readerTTSProgrammaticUntil = performance.now() + 180;
          window.scrollTo({ top, left, behavior: "auto" });
          return;
        }
        const omega = intent === "recenter" ? FOLLOW.recenterOmega : FOLLOW.followOmega;
        // Retarget an active glide in place so velocity stays continuous across rapid lines.
        if (scrollSpring && springOwnsViewport(scrollSpring)) {
          if (scrollSpring.vel * (top - scrollSpring.pos) < 0) scrollSpring.vel = 0;
          scrollSpring.target = top;
          scrollSpring.left = left;
          scrollSpring.omega = omega;
          window.__readerTTSProgrammaticUntil = performance.now() + 180;
          return;
        }
        stopSpring();
        window.__readerTTSProgrammaticUntil = performance.now() + 180;
        scrollSpring = {
          pos: current,
          vel: 0,
          target: top,
          left,
          omega,
          lastTime: performance.now(),
          expectedY: current,
          expectedX: window.scrollX,
          rafId: 0
        };
        scrollSpring.rafId = requestAnimationFrame(stepSpring);
      }

      // Called on mousedown: the page stays exactly where it is for the click or drag.
      window.readerTTSStopScroll = function () {
        const moving = scrollSpring !== null || performance.now() < window.__readerTTSProgrammaticUntil;
        stopSpring();
        // Also halts a native smooth scroll the app started.
        if (moving) window.scrollTo({ top: window.scrollY, left: window.scrollX, behavior: "auto" });
      };

      function userGestureScroll() {
        stopSpring();
        window.__readerTTSProgrammaticUntil = 0;
        userScrolled();
      }
      const SCROLL_KEYS = new Set(["PageDown", "PageUp", "ArrowDown", "ArrowUp", "Home", "End"]);
      const onTTSKeyDown = event => {
        if (!window.__readerTTSActive || event.metaKey || event.ctrlKey || event.altKey) return;
        if (SCROLL_KEYS.has(event.key)) userGestureScroll();
      };
      const onTTSWindowScroll = () => {
        if (scrollSpring) return;
        const now = performance.now();
        // A native smooth scroll the app started keeps its window open until it ends.
        if (now <= window.__readerTTSProgrammaticUntil) {
          window.__readerTTSProgrammaticUntil = Math.max(window.__readerTTSProgrammaticUntil, now + 120);
          return;
        }
        userScrolled();
      };
      const onTTSSubScroll = event => {
        if (event.target !== document) scheduleRepaint();
      };
      let ttsGestureListenersAttached = false;
      function syncTTSGestureListeners(active) {
        if (active === ttsGestureListenersAttached) return;
        ttsGestureListenersAttached = active;
        if (active) {
          window.addEventListener("wheel", userGestureScroll, { passive: true });
          window.addEventListener("touchmove", userGestureScroll, { passive: true });
          window.addEventListener("keydown", onTTSKeyDown, { passive: true });
          window.addEventListener("scroll", onTTSWindowScroll, { passive: true });
          document.addEventListener("scroll", onTTSSubScroll, { capture: true, passive: true });
        } else {
          window.removeEventListener("wheel", userGestureScroll, { passive: true });
          window.removeEventListener("touchmove", userGestureScroll, { passive: true });
          window.removeEventListener("keydown", onTTSKeyDown, { passive: true });
          window.removeEventListener("scroll", onTTSWindowScroll, { passive: true });
          document.removeEventListener("scroll", onTTSSubScroll, { capture: true, passive: true });
        }
      }

"""#
}
