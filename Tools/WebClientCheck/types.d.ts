// MediaServerKit API DTO type definitions for ArkServer WebClient (#56)

interface MediaItemDTO {
  id: string;
  originalFilename: string;
  mediaType: "video" | "photo";
  duration: number;
  fileSize?: number;
  importDate?: string;
  creationDate?: string | null;
  modifiedDate?: string | null;
  isFavorite?: boolean;
  isInTrash?: boolean;
}

interface AlbumDTO {
  id: string;
  name: string;
  displayTitle?: string;
  type: "video" | "photo" | "mixed";
  videoIDs: string[];
}

interface SyncDocumentDTO {
  version?: number;
  updatedAt?: string;
  progress?: Record<string, { t: number; at: number }>;
  favorites?: Record<string, { on: boolean; at: number }>;
  shortsFavorites?: Record<string, { on: boolean; t: number; at: number }>;
  history?: Array<{ id: string; at: number }>;
  historyRemoved?: Record<string, number>;
}

interface ServerStatusDTO {
  isRunning?: boolean;
  port?: number;
  maxUploadBytes?: number;
}
