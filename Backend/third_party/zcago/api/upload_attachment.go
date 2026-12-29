package api

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"slices"
	"strconv"
	"time"

	"github.com/amrakk/zcago/config"
	"github.com/amrakk/zcago/errs"
	"github.com/amrakk/zcago/internal/httpx"
	"github.com/amrakk/zcago/internal/jsonx"
	"github.com/amrakk/zcago/model"
	"github.com/amrakk/zcago/session"
	"golang.org/x/sync/errgroup"
)

type (
	fileData struct {
		FileName  string `json:"fileName"`
		TotalSize int64  `json:"totalSize"`

		Width  *int `json:"width,omitempty"`
		Height *int `json:"height,omitempty"`
	}
	attachmentParams struct {
		ToID       *string `json:"toid,omitempty"`
		Grid       *string `json:"grid,omitempty"`
		TotalChunk int     `json:"totalChunk"`
		FileName   string  `json:"fileName"`
		ClientID   int64   `json:"clientId"`
		TotalSize  int64   `json:"totalSize"`
		IMEI       string  `json:"imei"`
		IsE2EE     int     `json:"isE2EE"`
		JXL        int     `json:"jxl"`
		ChunkID    int     `json:"chunkId"`
	}
	fileAttachmentData struct {
		FileType model.FileType `json:"fileType"` // "video" | "others"
		Reader   io.Reader
		FileData fileData               `json:"fileData"`
		Params   attachmentParams       `json:"params"`
		Source   model.AttachmentSource `json:"source"`
	}

	rawResponse struct {
		Finished     bool `json:"finished"`
		ClientFileID int  `json:"clientFileId"`
		ChunkID      int  `json:"chunkId"`

		FileID  *string `json:"fileId,omitempty"`
		PhotoID *string `json:"photoId,omitempty"` // ThreadTypeGroup return int

		HDURL     *string `json:"hdUrl,omitempty"`
		NormalURL *string `json:"normalUrl,omitempty"`
		ThumbURL  *string `json:"thumbUrl,omitempty"`
	}

	UploadAttachment struct {
		Finished     bool           `json:"finished"`
		ClientFileID int            `json:"clientFileId"`
		ChunkID      int            `json:"chunkId"`
		FileType     model.FileType `json:"fileType"` // "image" | "video" | "others"
		TotalSize    int64          `json:"totalSize"`

		Image *UploadImageInfo `json:"-"`
		File  *UploadFileInfo  `json:"-"`
	}
	UploadImageInfo struct {
		PhotoID   string `json:"photoId"`
		HDURL     string `json:"hdUrl"`
		ThumbURL  string `json:"thumbUrl"`
		NormalURL string `json:"normalUrl"`
		Width     int    `json:"width"`
		Height    int    `json:"height"`
		HDSize    int64  `json:"hdSize"`
	}
	UploadFileInfo struct {
		FileID   string `json:"fileId"`
		FileURL  string `json:"fileUrl"`
		FileName string `json:"fileName"`
		Checksum string `json:"checksum"`
	}

	UploadAttachmentResponse = []UploadAttachment
	UploadAttachmentFn       = func(ctx context.Context, threadID string, threadType model.ThreadType, sources ...model.AttachmentSource) (UploadAttachmentResponse, error)
)

func (a *api) UploadAttachment(ctx context.Context, threadID string, threadType model.ThreadType, sources ...model.AttachmentSource) (UploadAttachmentResponse, error) {
	return a.e.UploadAttachment(ctx, threadID, threadType, sources...)
}

var uploadAttachmentFactory = apiFactory[UploadAttachmentResponse, UploadAttachmentFn]()(
	func(a *api, sc session.Context, u factoryUtils[UploadAttachmentResponse]) (UploadAttachmentFn, error) {
		base := jsonx.FirstOr(sc.GetZpwService("file"), "")
		serviceURL := u.MakeURL(base+"/api", nil, false)
		shareFile := sc.Settings().Features.ShareFile

		pathMap := map[model.FileType]string{
			model.FileTypeImage: "/photo_original/upload",
			model.FileTypeVideo: "/asyncfile/upload",
			model.FileTypeOther: "/asyncfile/upload",
		}

		isExceedMaxFile := func(totalFile int) bool {
			return totalFile > shareFile.MaxFile
		}

		isExceedMaxFileSize := func(totalSize int64) bool {
			return totalSize > shareFile.MaxSizeShareFileV3*1024*1024
		}

		isValidExtension := func(ext string) bool {
			return slices.Index(shareFile.RestrictedExtFile, ext) == -1
		}

		return func(ctx context.Context, threadID string, threadType model.ThreadType, sources ...model.AttachmentSource) (UploadAttachmentResponse, error) {
			if len(sources) == 0 {
				return nil, errs.ErrSourceEmpty
			}
			if isExceedMaxFile(len(sources)) {
				return nil, errs.ErrExceedMaxFile
			}

			clientID := time.Now().UnixMilli()
			chunkSize := shareFile.ChunkSizeFile
			isGroup := threadType == model.ThreadTypeGroup

			if chunkSize <= 0 {
				return nil, errors.New("invalid upload chunk size")
			}
			attachments := make([]fileAttachmentData, 0, len(sources))
			for _, source := range sources {
				if err := ctx.Err(); err != nil {
					return nil, err
				}
				var fileMetadata model.AttachmentMetadata
				var fileName string
				var reader io.Reader
				if f := source.String(); f != "" {
					var err error
					fileMetadata, fileName, err = sc.GetImageMetadata(f)
					if err != nil {
						return nil, err
					}
				} else if obj := source.Object(); obj != nil && obj.Data != nil {
					reader, fileName, fileMetadata = obj.Data, obj.Filename, obj.Metadata
				} else {
					return nil, errs.ErrSourceEmpty
				}
				ext := source.GetExtension()
				if !isValidExtension(ext) {
					return nil, errs.ErrInvalidExtension
				}
				if fileMetadata.Size <= 0 {
					return nil, errs.ErrSourceEmpty
				}
				if isExceedMaxFileSize(fileMetadata.Size) {
					return nil, errs.ErrExceedMaxFileSize
				}
				params := attachmentParams{
					FileName:   fileName,
					ClientID:   clientID,
					TotalSize:  fileMetadata.Size,
					IMEI:       sc.IMEI(),
					IsE2EE:     0,
					JXL:        0,
					ChunkID:    1,
					TotalChunk: int(1 + (fileMetadata.Size-1)/chunkSize),
				}
				clientID++

				if isGroup {
					params.Grid = &threadID
				} else {
					params.ToID = &threadID
				}

				var fileType model.FileType
				switch ext {
				case "jpg", "jpeg", "png", "webp":
					fileType = model.FileTypeImage
				case "mp4":
					fileType = model.FileTypeVideo
				default:
					fileType = model.FileTypeOther
				}

				attachments = append(attachments, fileAttachmentData{
					FileType: fileType,
					Reader:   reader,
					FileData: fileData{
						FileName:  fileName,
						TotalSize: fileMetadata.Size,
						Width:     &fileMetadata.Width,
						Height:    &fileMetadata.Height,
					},
					Params: params,
					Source: source,
				})
			}

			typeParam := "2"
			if isGroup {
				typeParam = "11"
			}

			targetServiceURL := serviceURL
			if isGroup {
				targetServiceURL += "/group"
			} else {
				targetServiceURL += "/message"
			}

			results := make([]UploadAttachment, 0, len(attachments))
			for _, attachment := range attachments {
				result, err := uploadOne(ctx, sc, attachment, chunkSize, func(ctx context.Context, params attachmentParams, form *httpx.FormData) (rawResponse, error) {
					enc, err := u.EncodeAES(jsonx.Stringify(params))
					if err != nil {
						return rawResponse{}, errs.WrapZCA("failed to encrypt params", "api.UploadAttachment", err)
					}
					url := u.MakeURL(targetServiceURL+pathMap[attachment.FileType], map[string]any{"type": typeParam, "params": enc}, true)
					resp, err := u.Request(ctx, url, &httpx.RequestOptions{Method: http.MethodPost, Headers: form.Header, Body: form.Body})
					if err != nil {
						return rawResponse{}, err
					}
					defer resp.Body.Close()
					return resolveResponse[rawResponse](sc, resp, true)
				})
				if err != nil {
					return nil, err
				}
				results = append(results, result)
			}
			return results, nil
		}, nil
	},
)

type sendChunk func(context.Context, attachmentParams, *httpx.FormData) (rawResponse, error)

func uploadOne(ctx context.Context, sc session.Context, a fileAttachmentData, chunkSize int64, send sendChunk) (UploadAttachment, error) {
	var zero UploadAttachment
	if err := ctx.Err(); err != nil {
		return zero, err
	}
	src := a.Reader
	if path := a.Source.String(); path != "" {
		file, err := os.Open(path)
		if err != nil {
			return zero, err
		}
		defer file.Close()
		src = file
	}
	if src == nil {
		return zero, errs.ErrSourceEmpty
	}
	var watch *session.UploadWatch
	hash := md5.New()
	if a.FileType != model.FileTypeImage {
		watch = sc.UploadCallback().WatchUploads()
		defer watch.Close()
		src = io.TeeReader(src, hash)
	}
	data, err := streamChunks(ctx, src, a.Params, chunkSize, func(ctx context.Context, params attachmentParams, form *httpx.FormData) (rawResponse, error) {
		data, err := send(ctx, params, form)
		if err == nil && watch != nil && data.Finished && validUploadID(data.FileID) {
			watch.Bind(*data.FileID)
		}
		return data, err
	})
	if err != nil {
		return zero, err
	}
	result := UploadAttachment{
		FileType:     a.FileType,
		Finished:     data.Finished,
		ClientFileID: data.ClientFileID,
		ChunkID:      data.ChunkID,
		TotalSize:    a.FileData.TotalSize,
	}
	if a.FileType == model.FileTypeImage {
		if !validUploadID(data.PhotoID) || data.NormalURL == nil || *data.NormalURL == "" || a.FileData.Width == nil || a.FileData.Height == nil {
			return zero, errors.New("incomplete photo upload response")
		}
		normal := *data.NormalURL
		image := &UploadImageInfo{
			PhotoID:   *data.PhotoID,
			Width:     *a.FileData.Width,
			Height:    *a.FileData.Height,
			HDSize:    a.FileData.TotalSize,
			NormalURL: normal,
			HDURL:     normal,
			ThumbURL:  normal,
		}
		if data.HDURL != nil && *data.HDURL != "" {
			image.HDURL = *data.HDURL
		}
		if data.ThumbURL != nil && *data.ThumbURL != "" {
			image.ThumbURL = *data.ThumbURL
		}
		result.Image = image
	} else {
		if !validUploadID(data.FileID) {
			return zero, errors.New("missing upload file ID")
		}
		wait, cancel := context.WithTimeout(ctx, config.DefaultUploadCallbackTTL)
		defer cancel()
		event, err := watch.Wait(wait, *data.FileID)
		if err != nil {
			return zero, fmt.Errorf("waiting for upload confirmation: %w", err)
		}
		if event.FileURL == "" {
			return zero, errors.New("missing uploaded file URL")
		}
		result.File = &UploadFileInfo{
			FileID:   *data.FileID,
			FileURL:  event.FileURL,
			FileName: a.FileData.FileName,
			Checksum: hex.EncodeToString(hash.Sum(nil)),
		}
	}
	return result, nil
}

func validUploadID(id *string) bool { return id != nil && *id != "" && *id != "-1" }

// Keep at most two in-flight requests and one form being assembled. Read the
// source sequentially so non-seekable readers and file checksums work too.
func streamChunks(ctx context.Context, src io.Reader, params attachmentParams, size int64, send sendChunk) (rawResponse, error) {
	if size <= 0 || params.TotalSize <= 0 || int64(params.TotalChunk) != 1+(params.TotalSize-1)/size {
		return rawResponse{}, errors.New("invalid upload chunk layout")
	}
	type job struct {
		params attachmentParams
		form   *httpx.FormData
	}
	jobs := make(chan job)
	group, work := errgroup.WithContext(ctx)
	group.Go(func() error {
		defer close(jobs)
		remaining := params.TotalSize
		for i := 0; i < params.TotalChunk; i++ {
			if err := work.Err(); err != nil {
				return err
			}
			n := min(remaining, size)
			part := &io.LimitedReader{R: src, N: n}
			forms, err := httpx.BuildFormData("chunkContent", part, httpx.WithContentType("application/octet-stream"), httpx.WithFileName(params.FileName))
			if err != nil {
				return err
			}
			if part.N != 0 {
				return io.ErrUnexpectedEOF
			}
			remaining -= n
			if remaining == 0 {
				// Reject mismatched metadata before sending the last chunk.
				// Read only one extra byte; never buffer the rest of the source.
				if err := work.Err(); err != nil {
					return err
				}
				var extra [1]byte
				switch _, err := io.ReadFull(src, extra[:]); {
				case err == nil:
					return errors.New("upload source exceeds declared size")
				case errors.Is(err, io.EOF):
				default:
					return err
				}
			}
			p := params
			p.ChunkID += i
			select {
			case jobs <- job{p, forms[0]}:
			case <-work.Done():
				return work.Err()
			}
		}
		return nil
	})
	var results [2]rawResponse
	for i := range results {
		group.Go(func() error {
			for j := range jobs {
				if err := work.Err(); err != nil {
					return err
				}
				data, err := send(work, j.params, j.form)
				if err != nil {
					return err
				}
				if validUploadID(data.PhotoID) || validUploadID(data.FileID) {
					if !results[i].Finished || data.Finished {
						results[i] = data
					}
				}
			}
			return nil
		})
	}
	if err := group.Wait(); err != nil {
		return rawResponse{}, err
	}
	if err := ctx.Err(); err != nil {
		return rawResponse{}, err
	}
	if results[1].Finished || !(validUploadID(results[0].FileID) || validUploadID(results[0].PhotoID)) {
		return results[1], nil
	}
	return results[0], nil
}

func (r *rawResponse) UnmarshalJSON(data []byte) error {
	type alias rawResponse
	aux := &struct {
		*alias

		Finished any             `json:"finished"`
		PhotoID  json.RawMessage `json:"photoId"`
	}{
		alias: (*alias)(r),
	}

	if err := json.Unmarshal(data, &aux); err != nil {
		return err
	}

	r.PhotoID = nil
	if len(aux.PhotoID) > 0 && string(aux.PhotoID) != "null" {
		var id string
		if aux.PhotoID[0] == '"' {
			if err := json.Unmarshal(aux.PhotoID, &id); err != nil {
				return err
			}
		} else {
			if _, err := strconv.ParseUint(string(aux.PhotoID), 10, 64); err != nil && string(aux.PhotoID) != "-1" {
				return errors.New("invalid photo ID")
			}
			id = string(aux.PhotoID)
		}
		r.PhotoID = &id
	}
	switch v := aux.Finished.(type) {
	case bool:
		r.Finished = v
	case json.Number:
		n, err := v.Int64()
		r.Finished = err == nil && n != 0
	case float64:
		r.Finished = v != 0
	default:
		r.Finished = false
	}

	return nil
}
