import { useRef } from "react"
import { Paperclip, Upload } from "lucide-react"

const IMAGE_ACCEPT = "image/png,image/jpeg,image/gif,image/webp"

/** The two attach buttons and their hidden file inputs. */
export function AttachButtons(props: {
  onImages: (files: File[]) => void
  onUpload: (files: File[]) => void
}) {
  const imageInputRef = useRef<HTMLInputElement>(null)
  const uploadInputRef = useRef<HTMLInputElement>(null)

  return (
    <>
      <button
        type="button"
        className="oi-icon-button"
        aria-label="Attach image"
        title="Attach image"
        onClick={() => imageInputRef.current?.click()}
      >
        <Paperclip size={16} aria-hidden />
      </button>
      <input
        ref={imageInputRef}
        type="file"
        accept={IMAGE_ACCEPT}
        multiple
        hidden
        onChange={(e) => {
          const files = [...(e.currentTarget.files ?? [])]
          e.currentTarget.value = ""
          if (files.length) props.onImages(files)
        }}
      />
      <button
        type="button"
        className="oi-icon-button"
        aria-label="Upload a file"
        title="Upload a file from this device"
        onClick={() => uploadInputRef.current?.click()}
      >
        <Upload size={16} aria-hidden />
      </button>
      <input
        ref={uploadInputRef}
        type="file"
        multiple
        hidden
        onChange={(e) => {
          const files = [...(e.currentTarget.files ?? [])]
          e.currentTarget.value = ""
          if (files.length) props.onUpload(files)
        }}
      />
    </>
  )
}
