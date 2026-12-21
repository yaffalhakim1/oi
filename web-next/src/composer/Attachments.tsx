import { X } from "lucide-react"
import type { ImageInput } from "../oi/api"
import { ImageThumb } from "../chat/ImageThumb"

export interface Attachment extends ImageInput {
  /** Data URL, for the thumbnail only. */
  url: string
}

export const IMAGE_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp"]
export const MAX_IMAGE = 5 * 1024 * 1024
export const MAX_IMAGES = 8

export function isImageFile(file: File): boolean {
  return IMAGE_TYPES.includes(file.type) && file.size <= MAX_IMAGE
}

export function readImage(file: File): Promise<Attachment | null> {
  if (!isImageFile(file)) return Promise.resolve(null)
  return new Promise((resolve) => {
    const reader = new FileReader()
    reader.onload = () => {
      const url = String(reader.result)
      resolve({ media_type: file.type, data: url.slice(url.indexOf(",") + 1), url })
    }
    reader.onerror = () => resolve(null)
    reader.readAsDataURL(file)
  })
}

/** Thumbnails of pasted images plus chips for files on their way to oi's machine. */
export function AttachmentStrip(props: {
  images: Attachment[]
  uploading: string[]
  onRemove: (index: number) => void
}) {
  if (props.images.length === 0 && props.uploading.length === 0) return null
  return (
    <div className="oi-attachments">
      {props.images.map((img, i) => (
        <div className="oi-attachment" key={i}>
          <ImageThumb src={img.url} alt={`Attached image ${i + 1}`} className="oi-attachment__open" />
          <button
            type="button"
            className="oi-attachment__remove"
            aria-label={`Remove image ${i + 1}`}
            onMouseDown={(e) => e.preventDefault()}
            onClick={() => props.onRemove(i)}
          >
            <X size={12} aria-hidden />
          </button>
        </div>
      ))}
      {props.uploading.map((name, i) => (
        <span className="oi-upload-chip" key={`${name}-${i}`}>
          <span className="oi-chip-dot oi-chip-dot--busy" aria-hidden />
          Uploading {name}…
        </span>
      ))}
    </div>
  )
}
