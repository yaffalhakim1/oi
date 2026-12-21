// An image thumbnail that opens the full picture in a native dialog.

import { useRef } from "react"
import type { ImageInput } from "../oi/api"

/** Data URL for an image sent or stored as a base64 block. */
export function imageDataUrl(img: ImageInput): string {
  return img.data.startsWith("data:") ? img.data : `data:${img.media_type};base64,${img.data}`
}

export function ImageThumb({ src, alt, className }: { src: string; alt: string; className?: string }) {
  const ref = useRef<HTMLDialogElement>(null)
  return (
    <>
      <button
        type="button"
        className={className ?? "oi-thumb"}
        aria-label={`View ${alt}`}
        title="View image"
        onClick={() => ref.current?.showModal()}
      >
        <img src={src} alt={alt} />
      </button>
      <dialog
        ref={ref}
        className="oi-image-dialog"
        aria-label={alt}
        onClick={(e) => {
          if (e.target === ref.current) ref.current?.close()
        }}
      >
        <img src={src} alt={alt} />
      </dialog>
    </>
  )
}
