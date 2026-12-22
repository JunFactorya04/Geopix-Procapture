// Run from alpha2go v0.3.0 with Go 1.26. This emits synthetic camera data, not user photos.
package main

import (
	"encoding/base64"
	"fmt"
	"github.com/knallli/alpha2go/ptpip"
	"time"
)

func main() {
	stamp := time.UnixMilli(1760000000000).UTC()
	var contents []ptpip.SonyContent
	for i := 0; i < 100; i++ {
		t := stamp.Add(time.Duration(i) * time.Second)
		files := []ptpip.SonyContentFile{{ID: 1, Path: fmt.Sprintf("A:/DCIM/100MSDCF/DSC%05d.JPG", i), Size: 4194307, Format: 0x3801, Width: 6000, Height: 4000}}
		if i == 0 {
			files = append(files, ptpip.SonyContentFile{ID: 2, Path: "A:/DCIM/100MSDCF/DSC00000.ARW", Size: 9000000, Format: 0xB101})
		}
		if i == 1 {
			files = append(files, ptpip.SonyContentFile{ID: 3, Path: "A:/clip.MP4", Size: 1 << 33, HasVideo: true, HasAudio: true})
		}
		contents = append(contents, ptpip.SonyContent{ID: 0x20000 + uint32(i), Type: 1, CreatedUTC: t, ModifiedUTC: t, CreatedLocal: t, ModifiedLocal: t, Protected: i == 0, Dummy: i == 2, ShotMarks: []byte{1, 2, 3}, Files: files})
	}
	for _, page := range [][]ptpip.SonyContent{contents, contents[:1], {}} {
		fmt.Println(base64.StdEncoding.EncodeToString(ptpip.EncodeSonyContentsInfoList(page)))
	}
}
