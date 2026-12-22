import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodChannel,
  MethodCall,
  MethodCallHandler,
  MethodResult,
  EventChannel,
  StreamHandler,
  EventSink,
  Any,
} from '@ohos/flutter_ohos';
import { formProvider, formBindingData } from '@kit.FormKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import dataPreferences from '@ohos.data.preferences';
import { PendingDeepLinkBridge } from './PendingDeepLinkBridge';

const TAG = 'HomeWidgetPlugin';
const METHOD_CHANNEL_NAME = 'home_widget';
const EVENT_CHANNEL_NAME = 'home_widget/updates';
/** Shared Preferences store name used by both the main app and FormExtensionAbility. */
const PREFERENCES_STORE_NAME = 'home_widget_data';
const INTERNAL_KEY_DATA_KEYS = '__dataKeys__';
/** HarmonyOS Preferences key length limit (bytes). */
const PREFERENCES_KEY_MAX_BYTES = 1024;
/** JSON array of active formIds maintained by the host FormExtensionAbility. */
const INTERNAL_KEY_FORM_IDS = 'formIds';
/** Optional formId written when the app is opened via a widget router event. */
const KEY_LAST_ROUTER_FORM_ID = 'lastRouterFormId';
/** Optional fallback deep-link URI key written to Preferences by the widget/ability side. */
const KEY_HOME_WIDGET_LAST_URL = 'homeWidgetLastUrl';

const IMAGE_EXTENSIONS: string[] = ['.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp'];

export class HomeWidgetPlugin implements FlutterPlugin, MethodCallHandler, StreamHandler {
  private channel: MethodChannel | null = null;
  private eventChannel: EventChannel | null = null;
  private applicationContext: Context | null = null;
  private widgetClickedSink: EventSink | null = null;
  private prefsCache: dataPreferences.Preferences | null = null;

  constructor() {
  }

  getUniqueClassName(): string {
    return 'HomeWidgetPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    const messenger = binding.getBinaryMessenger();
    this.channel = new MethodChannel(messenger, METHOD_CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    this.eventChannel = new EventChannel(messenger, EVENT_CHANNEL_NAME);
    this.eventChannel.setStreamHandler(this);
    this.applicationContext = binding.getApplicationContext();
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    if (this.channel !== null) {
      this.channel.setMethodCallHandler(null);
      this.channel = null;
    }
    if (this.eventChannel !== null) {
      this.eventChannel.setStreamHandler(null);
      this.eventChannel = null;
    }
    PendingDeepLinkBridge.clearUriListener();
    this.widgetClickedSink = null;
    this.prefsCache = null;
  }

  /** Validates that a Preferences key is non-empty and within the 1024-byte limit. */
  private static isKeyValid(key: string): boolean {
    if (key === undefined || key === null || key.length === 0) {
      return false;
    }
    return key.length <= PREFERENCES_KEY_MAX_BYTES;
  }

  /** Returns a cached Preferences instance for the shared widget store. */
  private async getPrefs(): Promise<dataPreferences.Preferences> {
    if (this.prefsCache !== null) {
      return this.prefsCache;
    }
    if (this.applicationContext === null) {
      throw new Error('Application context not set');
    }
    const context = this.applicationContext as common.UIAbilityContext;
    this.prefsCache = await dataPreferences.getPreferences(context, PREFERENCES_STORE_NAME);
    return this.prefsCache;
  }

  /**
   * Forces a fresh read from disk by evicting the process-level Preferences cache.
   *
   * Because FormExtensionAbility runs in a separate process, clearing only [prefsCache]
   * would still return the stale process-cached snapshot from `dataPreferences`.
   */
  private async reloadPrefs(): Promise<dataPreferences.Preferences> {
    this.prefsCache = null;
    if (this.applicationContext !== null) {
      try {
        const context = this.applicationContext as common.UIAbilityContext;
        await dataPreferences.removePreferencesFromCache(context, PREFERENCES_STORE_NAME);
      } catch (err) {
        const e = err as Error;
        console.warn(`${TAG} removePreferencesFromCache failed: ${e.message}`);
      }
    }
    return this.getPrefs();
  }

  /** StreamHandler: registers the deep-link listener when Flutter subscribes to `widgetClicked`. */
  onListen(_args: Any, events: EventSink): void {
    this.widgetClickedSink = events;
    PendingDeepLinkBridge.setOnUriListener((uri: string) => {
      if (this.widgetClickedSink !== null) {
        this.widgetClickedSink.success(uri);
      }
    });
  }

  /** StreamHandler: cleans up the deep-link listener when Flutter cancels subscription. */
  onCancel(_args: Any): void {
    PendingDeepLinkBridge.clearUriListener();
    this.widgetClickedSink = null;
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      switch (call.method) {
        case 'saveWidgetData':
          await this.saveWidgetData(call, result);
          break;
        case 'getWidgetData':
          await this.getWidgetData(call, result);
          break;
        case 'updateWidget':
          await this.updateWidget(call, result);
          break;
        case 'initiallyLaunchedFromHomeWidget':
          await this.initiallyLaunchedFromHomeWidget(result);
          break;
        case 'getInstalledWidgets':
          await this.getInstalledWidgets(result);
          break;
        case 'setAppGroupId':
          // No-op on OHOS: the main app and FormExtensionAbility share the same sandbox.
          result.success(true);
          break;
        case 'isRequestPinWidgetSupported':
          // OHOS does not expose a silent pin-widget API equivalent to Android's AppWidgetManager.
          result.success(false);
          break;
        case 'requestPinWidget':
          // No-op on OHOS.
          result.success(null);
          break;
        case 'updateWidgetPreview':
          // Android 15 Glance preview API is not applicable on OHOS; mirrors iOS returning false.
          result.success(false);
          break;
        case 'scheduleWidgetUpdates':
        case 'cancelScheduledWidgetUpdates':
        case 'canScheduleExactWidgetUpdates':
          // Scheduled AlarmManager updates are Android-only. On OHOS, configure `updateDuration` /
          // `scheduledUpdateTime` in `form_config.json` or call `formProvider.setFormNextRefreshTime`.
          // Mirrors iOS returning false.
          result.success(false);
          break;
        case 'initiallyLaunchedFromHomeWidgetConfigure':
        case 'finishHomeWidgetConfigure':
          // Android widget configuration activity lifecycle is not applicable on OHOS; mirrors iOS.
          result.success(null);
          break;
        case 'registerInteractivityCallback':
        case 'registerBackgroundCallback':
          // Background Dart isolate callbacks from widget interactions are not supported on OHOS.
          result.success(false);
          break;
        default:
          result.notImplemented();
          break;
      }
    } catch (err) {
      const e = err as Error;
      console.error(`${TAG} Error in ${call.method}: ${e.message}`);
      result.error('UNKNOWN', call.method, e.message);
    }
  }

  /**
   * Saves or deletes a key-value pair in Preferences (supports Boolean, Number, String).
   */
  private async saveWidgetData(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      const args: Map<string, ESObject> | null = call.args as Map<string, ESObject> | null;
      const idRaw: ESObject | undefined = args ? args.get('id') : undefined;
      const dataRaw: ESObject | undefined = args ? args.get('data') : undefined;
      const id: string = (idRaw !== null && idRaw !== undefined) ? String(idRaw) : '';
      if (!HomeWidgetPlugin.isKeyValid(id)) {
        result.error('-1', 'saveWidgetData: id must be a non-empty string (max 1024 bytes)', null);
        return;
      }

      const prefs = await this.getPrefs();

      if (dataRaw === undefined || dataRaw === null) {
        await prefs.delete(id);
        const keysJson: string = (await prefs.get(INTERNAL_KEY_DATA_KEYS, '[]')) as string;
        let keys: string[] = [];
        try {
          keys = JSON.parse(keysJson) as string[];
        } catch (_e) {
          keys = [];
        }
        keys = keys.filter((k: string) => k !== id);
        await prefs.put(INTERNAL_KEY_DATA_KEYS, JSON.stringify(keys));
      } else {
        if (typeof dataRaw === 'boolean') {
          await prefs.put(id, dataRaw);
        } else if (typeof dataRaw === 'number' && Number.isFinite(dataRaw)) {
          await prefs.put(id, dataRaw);
        } else if (typeof dataRaw === 'string') {
          await prefs.put(id, dataRaw);
        } else {
          result.error('-10', 'Invalid Type. Supported: Boolean, Number, String.', null);
          return;
        }
        const keysJson: string = (await prefs.get(INTERNAL_KEY_DATA_KEYS, '[]')) as string;
        let keys: string[] = [];
        try {
          keys = JSON.parse(keysJson) as string[];
        } catch (_e) {
          keys = [];
        }
        if (!keys.includes(id)) {
          keys.push(id);
          await prefs.put(INTERNAL_KEY_DATA_KEYS, JSON.stringify(keys));
        }
      }
      await prefs.flush();
      result.success(true);
    } catch (err) {
      const e = err as Error;
      console.error(`${TAG} saveWidgetData failed: ${e.message}`);
      result.error('UNKNOWN', 'saveWidgetData', e.message);
    }
  }

  private async getHomeWidgetLastUrl(): Promise<string | undefined> {
    const pending: string | undefined = PendingDeepLinkBridge.getAndClear();
    if (pending !== undefined && pending !== null && pending !== '') {
      return pending;
    }
    try {
      const prefs = await this.reloadPrefs();
      const exists: boolean = await prefs.has(KEY_HOME_WIDGET_LAST_URL);
      if (exists) {
        const v = await prefs.get(KEY_HOME_WIDGET_LAST_URL, '');
        if (v !== undefined && v !== null && v !== '') {
          return typeof v === 'string' ? v : String(v);
        }
      }
    } catch (_e) {
      // ignore
    }
    return undefined;
  }

  private async initiallyLaunchedFromHomeWidget(result: MethodResult): Promise<void> {
    try {
      const uri = await this.getHomeWidgetLastUrl();
      result.success(uri ?? null);
    } catch (err) {
      const e = err as Error;
      console.error(`${TAG} initiallyLaunchedFromHomeWidget failed: ${e.message}`);
      result.success(null);
    }
  }

  /**
   * Returns a list of installed service widget entries based on the `formIds` stored in Preferences.
   * Each entry exposes `configuration: { formId }` via [HomeWidgetInfo.configuration].
   */
  private async getInstalledWidgets(result: MethodResult): Promise<void> {
    try {
      const prefs = await this.reloadPrefs();
      const formIds = await this.readFormIds(prefs);
      const list: Array<Record<string, ESObject>> = [];
      for (let i = 0; i < formIds.length; i++) {
        const config: Record<string, ESObject> = {};
        config['formId'] = formIds[i];
        const entry: Record<string, ESObject> = {};
        entry['configuration'] = config;
        list.push(entry);
      }
      result.success(list);
    } catch (err) {
      const e = err as Error;
      console.error(`${TAG} getInstalledWidgets failed: ${e.message}`);
      result.error('-5', `Failed to get installed widgets: ${e.message}`, null);
    }
  }

  /** Internal keys that should not be forwarded directly into formBindingData. */
  private static isInternalKey(key: string): boolean {
    return key === INTERNAL_KEY_FORM_IDS ||
      key === INTERNAL_KEY_DATA_KEYS ||
      key.startsWith('__');
  }

  /** Base64 data URIs exceed HarmonyOS formBindingData size limits and are excluded. */
  private static isExcludedFromFormData(value: ESObject): boolean {
    if (typeof value !== 'string') {
      return false;
    }
    return (value as string).startsWith('data:image/');
  }

  /** Detects sandbox image file paths (e.g. written by `saveImage` or `renderFlutterWidget`). */
  private static isSandboxImagePath(value: ESObject): boolean {
    if (typeof value !== 'string') {
      return false;
    }
    const path = (value as string).toLowerCase();
    if (!path.startsWith('/data/storage/')) {
      return false;
    }
    for (let i = 0; i < IMAGE_EXTENSIONS.length; i++) {
      if (path.endsWith(IMAGE_EXTENSIONS[i])) {
        return true;
      }
    }
    return false;
  }

  private async readFormIds(prefs: dataPreferences.Preferences): Promise<string[]> {
    const formIdsJson: string = (await prefs.get(INTERNAL_KEY_FORM_IDS, '[]')) as string;
    let formIds: string[] = [];
    try {
      const parsed: ESObject = JSON.parse(formIdsJson);
      if (Array.isArray(parsed)) {
        formIds = (parsed as ESObject[]).map((item: ESObject) => String(item));
      }
    } catch (_e) {
      console.error(`${TAG} Failed to parse formIds`);
      formIds = [];
    }
    return formIds;
  }

  /**
   * Reads all user key-value pairs from Preferences.
   * Prefers `prefs.getAll()` to avoid missing keys under concurrent writes, falling back to
   * the `__dataKeys__` registry if `getAll()` is unavailable.
   */
  private async getAllStoredData(prefs: dataPreferences.Preferences): Promise<Map<string, ESObject>> {
    const out: Map<string, ESObject> = new Map<string, ESObject>();
    try {
      const all: Object = await prefs.getAll();
      const obj = all as Record<string, ESObject>;
      const allKeys = Object.keys(obj);
      for (let i = 0; i < allKeys.length; i++) {
        const k = allKeys[i];
        if (HomeWidgetPlugin.isInternalKey(k)) {
          continue;
        }
        const v: ESObject = obj[k];
        if (v !== undefined && v !== null) {
          out.set(k, v);
        }
      }
      return out;
    } catch (err) {
      const e = err as Error;
      console.warn(`${TAG} getAll failed, falling back to __dataKeys__: ${e.message}`);
    }

    const keysJson: string = (await prefs.get(INTERNAL_KEY_DATA_KEYS, '[]')) as string;
    let keys: string[] = [];
    try {
      keys = JSON.parse(keysJson) as string[];
    } catch (_e) {
      keys = [];
    }
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (HomeWidgetPlugin.isInternalKey(k)) {
        continue;
      }
      const exists: boolean = await prefs.has(k);
      if (!exists) {
        continue;
      }
      const v: ESObject = (await prefs.get(k, '')) as ESObject;
      if (v !== undefined && v !== null) {
        out.set(k, v);
      }
    }
    return out;
  }

  private async getWidgetData(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      const args: Map<string, ESObject> | null = call.args as Map<string, ESObject> | null;
      const idRaw: ESObject | undefined = args ? args.get('id') : undefined;
      const defaultValue: ESObject | undefined = args ? args.get('defaultValue') : undefined;
      const id: string = (idRaw !== null && idRaw !== undefined) ? String(idRaw) : '';
      if (!HomeWidgetPlugin.isKeyValid(id)) {
        result.error('-2', 'InvalidArguments getWidgetData must be called with id', null);
        return;
      }

      if (id === KEY_HOME_WIDGET_LAST_URL) {
        const uri = await this.getHomeWidgetLastUrl();
        result.success(uri !== undefined ? uri : (defaultValue !== undefined ? defaultValue : null));
        return;
      }

      // Reload from disk to pick up cross-process writes made by FormExtensionAbility.
      const prefs = await this.reloadPrefs();
      const exists: boolean = await prefs.has(id);
      if (!exists) {
        result.success(defaultValue !== undefined ? defaultValue : null);
        return;
      }
      const fallback: string | number | boolean =
        (defaultValue !== undefined && defaultValue !== null)
          ? (defaultValue as string | number | boolean)
          : '';
      const value = await prefs.get(id, fallback);
      result.success(value !== undefined && value !== null ? value : (defaultValue !== undefined ? defaultValue : null));
    } catch (err) {
      const e = err as Error;
      console.error(`${TAG} getWidgetData failed: ${e.message}`);
      result.error('UNKNOWN', 'getWidgetData', e.message);
    }
  }

  private async updateWidget(_call: MethodCall, result: MethodResult): Promise<void> {
    const openedFds: number[] = [];
    try {
      // Evict process cache so formIds added by FormExtensionAbility are visible immediately.
      const prefs = await this.reloadPrefs();
      let formIds: string[] = await this.readFormIds(prefs);

      const lastRouterFormId: string = (await prefs.get(KEY_LAST_ROUTER_FORM_ID, '')) as string;
      if (lastRouterFormId.length > 0 && !formIds.includes(lastRouterFormId)) {
        formIds = [lastRouterFormId].concat(formIds);
      }

      if (formIds.length === 0) {
        console.warn(
          `${TAG} updateWidget: formIds is empty. Ensure your FormExtensionAbility stores added formIds in Preferences ("${PREFERENCES_STORE_NAME}", key "${INTERNAL_KEY_FORM_IDS}").`
        );
        result.success(true);
        return;
      }

      const allData: Map<string, ESObject> = await this.getAllStoredData(prefs);
      const formData: Record<string, ESObject> = {} as Record<string, ESObject>;
      const formImages: Record<string, number> = {} as Record<string, number>;
      let hasAnyFormImage = false;

      allData.forEach((v: ESObject, k: string) => {
        if (HomeWidgetPlugin.isExcludedFromFormData(v)) {
          return;
        }
        formData[k] = v;
        // HarmonyOS ArkUI service widgets display local images via `Image('memory://<key>')`
        // backed by file descriptors in `formImages`.
        if (HomeWidgetPlugin.isSandboxImagePath(v)) {
          try {
            const file: fs.File = fs.openSync(v as string, fs.OpenMode.READ_ONLY);
            openedFds.push(file.fd);
            formImages[k] = file.fd;
            hasAnyFormImage = true;
          } catch (e) {
            const msg = e instanceof Error ? e.message : String(e);
            console.warn(`${TAG} updateWidget: failed to open image for key "${k}": ${msg}`);
          }
        }
      });

      if (hasAnyFormImage) {
        formData['formImages'] = formImages;
      }
      formData['dataVersion'] = Date.now();

      const bindingData = formBindingData.createFormBindingData(formData);
      for (let i = 0; i < formIds.length; i++) {
        const formId = formIds[i];
        try {
          await formProvider.updateForm(formId, bindingData);
        } catch (e) {
          const msg = e instanceof Error ? e.message : String(e);
          console.error(`${TAG} Failed to update form ${formId}: ${msg}`);
        }
      }

      result.success(true);
    } catch (err) {
      const e = err as Error;
      console.error(`${TAG} updateWidget failed: ${e.message}`);
      result.error('UNKNOWN', 'updateWidget', e.message);
    } finally {
      for (let i = 0; i < openedFds.length; i++) {
        try {
          fs.closeSync(openedFds[i]);
        } catch (_e) {
          // ignore
        }
      }
    }
  }
}
