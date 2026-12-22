/**
 * In-memory bridge for pending widget deep-link URIs in the main ability process.
 *
 * Call [PendingDeepLinkBridge.setPending] from your host `EntryAbility` in `onCreate` and
 * `onNewWant` when the app is opened via a HarmonyOS service widget (`router` event).
 *
 * - If Flutter is already listening to `HomeWidget.widgetClicked`, the URI is pushed immediately
 *   over the `home_widget/updates` EventChannel.
 * - Otherwise it is held until `HomeWidget.initiallyLaunchedFromHomeWidget()` consumes and clears
 *   it via [getAndClear].
 */
export class PendingDeepLinkBridge {
  private static uri: string | undefined = undefined;
  private static onUriListener: ((uri: string) => void) | undefined = undefined;

  /** Stores a pending deep-link URI and forwards it immediately if a stream listener is active. */
  static setPending(u: string): void {
    PendingDeepLinkBridge.uri = u;
    if (PendingDeepLinkBridge.onUriListener !== undefined) {
      PendingDeepLinkBridge.onUriListener(u);
    }
  }

  /** Reads and clears the stored pending URI (consumed by initiallyLaunchedFromHomeWidget). */
  static getAndClear(): string | undefined {
    const u = PendingDeepLinkBridge.uri;
    PendingDeepLinkBridge.uri = undefined;
    return u;
  }

  /** Registers the EventChannel listener used to push clicks to `HomeWidget.widgetClicked`. */
  static setOnUriListener(callback: (uri: string) => void): void {
    PendingDeepLinkBridge.onUriListener = callback;
  }

  /** Clears the active EventChannel listener. */
  static clearUriListener(): void {
    PendingDeepLinkBridge.onUriListener = undefined;
  }
}
