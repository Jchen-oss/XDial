//go:build windows

package windowsservice

import (
	"errors"
	"io"
	"os"
	"unsafe"

	"golang.org/x/sys/windows"
)

// ErrPolicyNotPrivate means the installer did not protect the state directory
// or policy file from the admitted user and broad principals.
var ErrPolicyNotPrivate = errors.New("service policy is not private")

const writeMask = windows.FILE_WRITE_DATA | windows.FILE_APPEND_DATA | windows.FILE_WRITE_EA | windows.FILE_WRITE_ATTRIBUTES | windows.DELETE | windows.WRITE_DAC | windows.WRITE_OWNER | windows.GENERIC_WRITE | windows.GENERIC_ALL | windows.MAXIMUM_ALLOWED | windows.FILE_GENERIC_WRITE

func rejectReparse(path string) error {
	ptr, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	handle, err := windows.CreateFile(ptr, windows.GENERIC_READ, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_OPEN_REPARSE_POINT|windows.FILE_FLAG_BACKUP_SEMANTICS, 0)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(handle)
	var info windows.ByHandleFileInformation
	if err = windows.GetFileInformationByHandle(handle, &info); err != nil {
		return err
	}
	if info.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return errors.New("reparse point is not a service path")
	}
	return nil
}

func readLimited(path string, limit int) ([]byte, error) {
	if err := rejectReparse(path); err != nil {
		return nil, err
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("policy must be a regular file")
	}
	raw, err := io.ReadAll(io.LimitReader(f, int64(limit+1)))
	if err != nil {
		return nil, err
	}
	if len(raw) > limit {
		return nil, errors.New("invalid service policy")
	}
	return raw, nil
}

func privateObject(path, userSID, logonSID string) error {
	sd, err := windows.GetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return err
	}
	control, _, err := sd.Control()
	if err != nil {
		return err
	}
	if control&windows.SE_DACL_PRESENT == 0 || control&windows.SE_DACL_PROTECTED == 0 {
		return ErrPolicyNotPrivate
	}
	dacl, _, err := sd.DACL()
	if err != nil || dacl == nil {
		return ErrPolicyNotPrivate
	}
	forbidden := map[string]struct{}{
		"S-1-1-0": {}, "S-1-5-11": {}, "S-1-5-32-545": {},
		userSID: {}, logonSID: {},
	}
	for i := uint16(0); i < dacl.AceCount; i++ {
		var ace *windows.ACCESS_ALLOWED_ACE
		if err = windows.GetAce(dacl, uint32(i), &ace); err != nil {
			return err
		}
		if ace.Header.AceType == windows.ACCESS_DENIED_ACE_TYPE {
			continue
		}
		if ace.Header.AceType != windows.ACCESS_ALLOWED_ACE_TYPE {
			return ErrPolicyNotPrivate
		}
		if ace.Mask&writeMask != 0 && sidForbidden(ace, forbidden) {
			return ErrPolicyNotPrivate
		}
	}
	return nil
}

func sidForbidden(ace *windows.ACCESS_ALLOWED_ACE, forbidden map[string]struct{}) bool {
	sid := (*windows.SID)(unsafe.Pointer(&ace.SidStart))
	_, ok := forbidden[sid.String()]
	return ok
}
