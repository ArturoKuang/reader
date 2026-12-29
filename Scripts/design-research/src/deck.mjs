// A separate set of scenes gates every finalist. Keep their results out of proposal selection.
import { quotes } from './viewer.mjs';
const args =
  'The secret is in the shape of the ground. Over a short distance the Earth looks flat, but a traveller who goes far enough can see it curve away.';
const long =
  'Even on a steep, high mountain, the horizon is curved. Only the direction feels constant. Imagine the path of the stone without a force acting on it. Why is falling so hard to see?';
const title =
  'The science of motion and the scale of the solar system in historical accounts of astronomy';
const severalLines = 'An earlier note stretches across several lines. '.repeat(11);
const cases = [
  ['android', 360, 780, 'night', 1, 1, true, 0, 'highlight'],
  ['ipad', 480, 450, 'quiet', 1, 1, long, 0.58, 'note'],
  ['iphone', 320, 568, 'original', 1, 1, false, 0.92, 'note'],
  ['iphone', 375, 667, 'night', 0, 1.3, long, 0.52, 'explain'],
  ['android', 320, 640, 'paper', 3, 1.5, false, 0.7, 'note'],
  ['ipad', 1024, 768, 'original', 4, 1, true, 0.29, 'highlight'],
  ['ipad', 720, 320, 'paper', 3, 1.4, long, 0.32, 'note'],
  ['android', 412, 850, 'quiet', 6, 1, true, 0.52, 'highlight'],
  ['iphone', 393, 852, 'night', 2, 1, false, 0.18, 'note'],
  ['ipad', 1000, 700, 'paper', 6, 0.9, false, 0.81, 'explain'],
  ['ipad', 840, 390, 'original', 1, 1.2, long, 0.5, 'highlight', title],
  ['android', 365, 720, 'night', 3, 1.25, true, 0.72, 'note', title],
];
const held = [
  ['iphone', 390, 844, 'paper', 1, 1.15, true, 0.12, 'note'],
  ['ipad', 580, 331, 'original', 1, 1.3, long, 0.5, 'highlight', title],
  ['ipad', 1366, 1024, 'quiet', 6, 1.3, false, 0.77, 'note'],
  ['android', 432, 690, 'night', 1, 1.1, true, 0.32, 'highlight'],
  ['android', 344, 620, 'original', 5, 1.35, long, 0.27, 'note'],
  ['ipad', 999, 720, 'paper', 4, 1.3, false, 0.95, 'explain'],
  ['ipad', 500, 413, 'night', 3, 0.95, long, 0.52, 'note'],
  ['iphone', 428, 926, 'quiet', 2, 1, true, 0.04, 'highlight'],
  ['android', 320, 520, 'night', 1, 1.2, long, 0.51, 'note', title],
  ['iphone', 375, 665, 'paper', 6, 0.9, true, 0.8, 'note'],
  ['ipad', 1030, 768, 'original', 6, 1.6, true, 0.6, 'explain', title],
  ['ipad', 720, 386, 'night', 3, 1.45, long, 0.23, 'note'],
];
const markdown = cases
  .concat(held)
  .map(([os, width, height, theme, q, scale, earlier, position, task, sourceTitle], i) => ({
    format: 'md',
    i,
    os,
    width,
    height,
    theme,
    q,
    scale,
    earlier,
    position,
    task,
    sourceTitle,
    quote: q === 6 ? args : quotes[q],
    reduced: ![3, 8, 15, 19, 22].includes(i),
  }));

const books = [
  ['iphone', 390, 844, 'paper', 'Call me Ishmael.', 1.15, true, 'note'],
  ['ipad', 740, 480, 'original', 'never mind how long precisely', 1.3, long, 'highlight'],
  ['android', 355, 648, 'quiet', 'Ishmael', 1, false, 'word'],
  ['android', 640, 360, 'night', 'Call me Ishmael.', 1.1, true, 'explain'],
  ['iphone', 320, 568, 'original', 'watery part of the world.', 1.4, long, 'note'],
  ['ipad', 1133, 744, 'paper', 'damp, drizzly November', 1.5, false, 'highlight'],
  // At this landscape height a two-pixel change can turn a single row
  // into a stack. Include that transition in the per-scene area check.
  ['iphone', 812, 375, 'original', 'spleen', 1.2, severalLines, 'note'],
  // A one-line excerpt can also jump to four lines on a short, narrow screen.
  ['android', 335, 432, 'original', 'never mind how long precisely', 1.55, severalLines, 'highlight'],
];
const additional = ['pdf', 'epub'].flatMap((format, j) =>
  books.map(([os, width, height, theme, quote, scale, earlier, task], k) => ({
    i: markdown.length + j * books.length + k,
    os,
    width,
    height,
    theme,
    quote,
    scale,
    earlier,
    task,
    format,
    reduced: k % 3 !== 1,
  })),
);
export const train = markdown.slice(0, cases.length);
export const audit = [...markdown.slice(cases.length), ...additional];
