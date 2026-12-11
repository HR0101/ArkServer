// MediaServerKit API DTO & runtime boundary validators for WebClient TS migration (#56)

export interface MediaItemDTO {
  readonly id: string;
  readonly originalFilename: string;
  readonly mediaType: "video" | "photo";
  readonly duration: number;
  readonly fileSize?: number;
  readonly importDate?: string;
  readonly creationDate?: string | null;
  readonly modifiedDate?: string | null;
  readonly isFavorite?: boolean;
  readonly isInTrash?: boolean;
}

export interface AlbumDTO {
  readonly id: string;
  readonly name: string;
  readonly displayTitle?: string;
  readonly type: "video" | "photo" | "mixed";
  readonly videoIDs: readonly string[];
}

export interface SyncProgressEntry {
  readonly t: number;
  readonly at: number;
}

export interface SyncFavoriteMark {
  readonly on: boolean;
  readonly at: number;
}

export interface SyncDocumentDTO {
  readonly version?: number;
  readonly updatedAt?: string;
  readonly progress?: Record<string, SyncProgressEntry>;
  readonly favorites?: Record<string, SyncFavoriteMark>;
  readonly history?: Array<{ readonly id: string; readonly at: number }>;
  readonly historyRemoved?: Record<string, number>;
}

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function parseMediaItemDTO(raw: unknown): MediaItemDTO | null {
  if (!isRecord(raw)) return null;
  if (typeof raw.id !== "string" || raw.id.length === 0) return null;
  if (typeof raw.originalFilename !== "string") return null;
  if (raw.mediaType !== "video" && raw.mediaType !== "photo") return null;
  if (typeof raw.duration !== "number" || !Number.isFinite(raw.duration)) return null;
  return {
    id: raw.id,
    originalFilename: raw.originalFilename,
    mediaType: raw.mediaType,
    duration: Math.max(0, raw.duration),
    fileSize: typeof raw.fileSize === "number" ? raw.fileSize : undefined,
    importDate: typeof raw.importDate === "string" ? raw.importDate : undefined,
    creationDate: typeof raw.creationDate === "string" || raw.creationDate === null ? raw.creationDate : undefined,
    modifiedDate: typeof raw.modifiedDate === "string" || raw.modifiedDate === null ? raw.modifiedDate : undefined,
    isFavorite: typeof raw.isFavorite === "boolean" ? raw.isFavorite : undefined,
    isInTrash: typeof raw.isInTrash === "boolean" ? raw.isInTrash : undefined,
  };
}

export function parseAlbumDTO(raw: unknown): AlbumDTO | null {
  if (!isRecord(raw)) return null;
  if (typeof raw.id !== "string" || raw.id.length === 0) return null;
  if (typeof raw.name !== "string") return null;
  if (raw.type !== "video" && raw.type !== "photo" && raw.type !== "mixed") return null;
  if (!Array.isArray(raw.videoIDs)) return null;
  const videoIDs = raw.videoIDs.filter((item): item is string => typeof item === "string");
  return {
    id: raw.id,
    name: raw.name,
    displayTitle: typeof raw.displayTitle === "string" ? raw.displayTitle : undefined,
    type: raw.type,
    videoIDs,
  };
}

export function parseSyncDocumentDTO(raw: unknown): SyncDocumentDTO | null {
  if (!isRecord(raw)) return null;
  const result: {
    version?: number;
    updatedAt?: string;
    progress?: Record<string, SyncProgressEntry>;
    favorites?: Record<string, SyncFavoriteMark>;
    history?: Array<{ readonly id: string; readonly at: number }>;
    historyRemoved?: Record<string, number>;
  } = {};
  if (typeof raw.version === "number" && Number.isFinite(raw.version)) result.version = raw.version;
  if (typeof raw.updatedAt === "string") result.updatedAt = raw.updatedAt;
  if (isRecord(raw.progress)) {
    const progress: Record<string, SyncProgressEntry> = {};
    for (const [k, v] of Object.entries(raw.progress)) {
      if (isRecord(v) && typeof v.t === "number" && Number.isFinite(v.t) && typeof v.at === "number" && Number.isFinite(v.at)) {
        progress[k] = { t: Math.max(0, v.t), at: v.at };
      }
    }
    result.progress = progress;
  }
  if (isRecord(raw.favorites)) {
    const favorites: Record<string, SyncFavoriteMark> = {};
    for (const [k, v] of Object.entries(raw.favorites)) {
      if (isRecord(v) && typeof v.on === "boolean" && typeof v.at === "number" && Number.isFinite(v.at)) {
        favorites[k] = { on: v.on, at: v.at };
      }
    }
    result.favorites = favorites;
  }
  if (Array.isArray(raw.history)) {
    result.history = raw.history.filter(
      (entry): entry is { readonly id: string; readonly at: number } =>
        isRecord(entry) && typeof entry.id === "string" && typeof entry.at === "number" && Number.isFinite(entry.at)
    );
  }
  if (isRecord(raw.historyRemoved)) {
    const removed: Record<string, number> = {};
    for (const [k, v] of Object.entries(raw.historyRemoved)) {
      if (typeof v === "number" && Number.isFinite(v)) removed[k] = v;
    }
    result.historyRemoved = removed;
  }
  return result;
}
