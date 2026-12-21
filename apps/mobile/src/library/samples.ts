import catalog from "../../assets/samples/catalog.json";
import { epubBook, pdfBook, sampleFilenames, sampleTitles } from "../reader/samples";
import { sha256OfFingerprint } from "../sync/controller";
import type { SampleBookSpec } from "./catalog";

/** Byte lengths of the bundled sample files. */
export const SAMPLE_PDF_SIZE = 1397;
export const SAMPLE_EPUB_SIZE = 2284;

export const sampleBooks: SampleBookSpec[] = [
  {
    title: catalog.markdown.title,
    format: "markdown",
    sha256: sha256OfFingerprint(catalog.markdown.fingerprint),
    fingerprint: catalog.markdown.fingerprint,
    size: catalog.markdown.size,
    filename: catalog.markdown.file,
    testID: "library-gravity",
  },
  {
    title: sampleTitles.pdf,
    format: "pdf",
    fingerprint: pdfBook.fingerprint,
    sha256: sha256OfFingerprint(pdfBook.fingerprint),
    size: SAMPLE_PDF_SIZE,
    docId: pdfBook.pdfId,
    filename: sampleFilenames.pdf,
    testID: "library-pdf",
  },
  {
    title: sampleTitles.epub,
    format: "epub",
    fingerprint: epubBook.fingerprint,
    sha256: sha256OfFingerprint(epubBook.fingerprint),
    size: SAMPLE_EPUB_SIZE,
    docId: epubBook.epubId,
    filename: sampleFilenames.epub,
    testID: "library-epub",
  },
];
