package zalo

import (
	"crypto/md5"
	"encoding/hex"
	"sort"
	"strings"
	"testing"
)

func TestGroupDesktopParamsSignature(t *testing.T) {
	params, err := groupDesktopParams("imei", "computer", "0123456789", 1700000000)
	if err != nil {
		t.Fatal(err)
	}
	if params.Get("type") != "24" || params.Get("enc_ver") != "v2" || params.Get("client_version") != "665" {
		t.Fatal("invalid desktop fields")
	}
	keys := []string{"client_version", "enc_ver", "params", "type", "zcid", "zcid_ext"}
	sort.Strings(keys)
	text := "zsecuregetlogininfo"
	for _, key := range keys {
		text += params.Get(key)
	}
	sum := md5.Sum([]byte(text))
	if params.Get("signkey") != hex.EncodeToString(sum[:]) || strings.Contains(params.Get("params"), "computer") {
		t.Fatal("invalid signature or payload")
	}
	zcid, err := hex.DecodeString(params.Get("zcid"))
	if err != nil || len(zcid)%16 != 0 || len(zcid) == 0 {
		t.Fatal("invalid zcid")
	}
}
