//go:build linux && !android

package linuxdesktop

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"time"

	"golang.org/x/sys/unix"
)

// OpError is a stable code from the service or this controller.
type OpError struct {
	Code string
	Err  error
}

func (e *OpError) Error() string {
	if e.Err != nil {
		return e.Code + ": " + e.Err.Error()
	}
	return e.Code
}
func (e *OpError) Unwrap() error { return e.Err }

// Explain returns a short description for a known code. Unknown codes stay
// visible separately; this text does not replace the code.
func Explain(code string) string {
	switch code {
	case "", "ok":
		return ""
	case "waiting_network":
		return "等待可用网络，连接意图已保留"
	case "unsupported_native_resolver_ingress":
		return "当前名称解析入口不能区分原应用，已拒绝连接"
	case "unsupported_resolver_dependency":
		return "系统解析器依赖未能通过校验"
	case "unsupported_underlay":
		return "当前系统网络不能作为完整的底层网络"
	case "maintenance_required":
		return "安装维护未完成，请先恢复或完成升级"
	case "cleanup_required":
		return "上次捕获未能完整撤销，需要恢复后再连接"
	case "revision_conflict":
		return "服务状态已变化，请再试一次"
	case "invalid_profile_or_missing_cache":
		return "配置无效，或缺少已验证的离线规则缓存"
	case "invalid_state":
		return "服务不在可接受这个操作的状态"
	case "profile_exceeds_control_limit":
		return "配置超过控制接口大小限制"
	case "service_unavailable":
		return "服务未运行或控制接口不可用"
	case "configuration_unreadable":
		return "配置库无法读取，原文件未改动"
	case "configuration_conflict":
		return "配置库已被其他版本更新，请重新打开"
	case "no_scenario":
		return "还没有可连接的场景"
	case "invalid_profile":
		return "配置无法导入或保存"
	default:
		return "操作未完成"
	}
}

// View is the desktop snapshot. It does not invent traffic rates.
type View struct {
	ServiceUp             bool
	Phase                 string
	Desired               bool
	Scenarios             []Scenario
	Code                  string
	NetworkObserverFailed bool
	CleanupRequired       bool
}

func (v View) StatusText() string {
	switch v.Phase {
	case "unavailable":
		return "服务未运行"
	case "disconnected":
		return "未连接"
	case "connecting":
		return "正在连接"
	case "connected":
		return "已连接"
	case "waiting_network":
		return "等待网络"
	case "backoff":
		return "正在重试"
	case "failed":
		return "连接失败"
	default:
		if v.Phase == "" {
			return "未知状态"
		}
		return v.Phase
	}
}

func (v View) ActionText() string {
	if v.Desired {
		if v.Phase == "connected" {
			return "断开"
		}
		return "取消"
	}
	return "连接"
}

// Controller binds the local library to the installed service.
type Controller struct {
	store   *Store
	service ServiceClient
}

func New(store *Store, service ServiceClient) *Controller {
	return &Controller{store: store, service: service}
}

func (c *Controller) Snapshot(ctx context.Context) View {
	view := View{Phase: "unavailable"}
	if c.store != nil {
		if scenes, err := c.store.Scenarios(); err == nil {
			view.Scenarios = scenes
		} else {
			view.Code = "configuration_unreadable"
			return view
		}
	}
	status, err := c.service.Status(ctx)
	if err != nil {
		view.Code = "service_unavailable"
		return view
	}
	return viewFrom(status, view.Scenarios, "")
}

func (c *Controller) Connect(ctx context.Context) (View, error) {
	lease, err := c.store.Lease()
	if err != nil {
		return c.fail(err)
	}
	defer lease.Close()
	runtime, err := c.store.Runtime()
	if err != nil {
		return c.fail(err)
	}
	scenes, err := scenariosFromRuntime(runtime)
	if err != nil {
		return c.fail(err)
	}
	active := false
	for _, scene := range scenes {
		if scene.Active {
			active = true
			break
		}
	}
	if !active {
		return c.fail(ErrNoScenario)
	}
	return c.mutate(ctx, "connect", runtime)
}

func (c *Controller) Disconnect(ctx context.Context) (View, error) {
	return c.mutate(ctx, "disconnect", "")
}

// SelectScenario saves a disconnected choice. A desired connection uses switch,
// or connect when the service is still parked without a core.
func (c *Controller) SelectScenario(ctx context.Context, id string) (View, error) {
	lease, err := c.store.Lease()
	if err != nil {
		return c.fail(err)
	}
	defer lease.Close()
	next, runtime, err := c.store.PreviewScenario(id)
	if err != nil {
		return c.fail(err)
	}
	current := c.Snapshot(ctx)
	if !current.ServiceUp || !current.Desired {
		if err = lease.Commit(next); err != nil {
			return c.fail(err)
		}
		return c.Snapshot(ctx), nil
	}
	before, err := c.service.Status(ctx)
	if err != nil {
		return c.fail(err)
	}
	op := "switch"
	if current.Phase != "connected" && current.Phase != "connecting" {
		op = "connect"
	}
	view, err := c.mutate(ctx, op, runtime)
	if coded(err) == "invalid_state" {
		other := "connect"
		if op == "connect" {
			other = "switch"
		}
		view, err = c.mutate(ctx, other, runtime)
	}
	if err != nil && coded(err) == "service_unavailable" {
		check, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		after, statusErr := c.service.Status(check)
		cancel()
		if statusErr == nil && after.Revision > before.Revision {
			if commitErr := lease.Commit(next); commitErr == nil {
				return c.Snapshot(ctx), nil
			}
		}
	}
	if err != nil {
		return view, err
	}
	if err = lease.Commit(next); err != nil {
		return c.fail(err)
	}
	return c.Snapshot(ctx), nil
}

func (c *Controller) Import(ctx context.Context, raw, name string) (View, error) {
	if err := c.store.ImportProfile(raw, name); err != nil {
		if errors.Is(err, ErrConflict) || errors.Is(err, ErrUnreadable) || errors.Is(err, ErrAbsent) {
			return c.fail(err)
		}
		view := c.Snapshot(ctx)
		view.Code = "invalid_profile"
		return view, &OpError{Code: "invalid_profile", Err: err}
	}
	return c.Snapshot(ctx), nil
}

func (c *Controller) mutate(ctx context.Context, operation, profile string) (View, error) {
	var last View
	for attempt := 0; attempt < 2; attempt++ {
		status, err := c.service.Status(ctx)
		if err != nil {
			return c.fail(err)
		}
		code, next, err := c.service.Call(ctx, operation, status, profile)
		if err != nil {
			return c.fail(err)
		}
		scenes, _ := c.store.Scenarios()
		last = viewFrom(next, scenes, code)
		if code == "revision_conflict" && attempt == 0 {
			continue
		}
		if code != "ok" && code != "waiting_network" {
			return last, &OpError{Code: code}
		}
		return last, nil
	}
	return last, &OpError{Code: last.Code}
}

func (c *Controller) fail(err error) (View, error) {
	view := View{Phase: "unavailable"}
	if c.store != nil {
		if scenes, sceneErr := c.store.Scenarios(); sceneErr == nil {
			view.Scenarios = scenes
			view.Phase = "disconnected"
		}
	}
	var op *OpError
	switch {
	case errors.As(err, &op):
		view.Code = op.Code
		return view, err
	case errors.Is(err, ErrConflict):
		view.Code = "configuration_conflict"
	case errors.Is(err, ErrNoScenario):
		view.Code = "no_scenario"
	case errors.Is(err, ErrAbsent), errors.Is(err, ErrUnreadable):
		view.Code = "configuration_unreadable"
	default:
		view.Code = "service_unavailable"
		view.Phase = "unavailable"
		err = &OpError{Code: view.Code, Err: err}
	}
	if view.Code != "service_unavailable" && view.Code != "" {
		err = &OpError{Code: view.Code, Err: err}
	}
	return view, err
}

func viewFrom(status serviceStatus, scenes []Scenario, code string) View {
	var state connectionState
	if len(status.Connection) != 0 {
		json.Unmarshal(status.Connection, &state)
	}
	phase := state.Phase
	if phase == "" {
		phase = "disconnected"
	}
	view := View{
		ServiceUp:             true,
		Phase:                 phase,
		Desired:               state.Desired,
		Scenarios:             scenes,
		Code:                  code,
		NetworkObserverFailed: status.NetworkObserverFailed,
		CleanupRequired:       status.CleanupRequired,
	}
	if status.CleanupRequired && view.Code == "" {
		view.Code = "cleanup_required"
	}
	if status.NetworkObserverFailed && view.Code == "" {
		view.Code = "network_observer_failed"
	}
	return view
}

func coded(err error) string {
	var op *OpError
	if errors.As(err, &op) {
		return op.Code
	}
	return ""
}

// ReadUserFile reads a regular file the user selected. It does not follow the
// final symlink and does not send the path to the service.
func ReadUserFile(path string) ([]byte, error) {
	if path == "" || len(path) > 4096 || containsNUL(path) {
		return nil, ErrUnreadable
	}
	file, err := os.OpenFile(path, os.O_RDONLY|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0)
	if err != nil {
		return nil, ErrUnreadable
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > maxImport {
		return nil, ErrUnreadable
	}
	buf := make([]byte, info.Size())
	n, err := file.Read(buf)
	if err != nil && n != len(buf) {
		return nil, ErrUnreadable
	}
	if n != len(buf) {
		return nil, ErrUnreadable
	}
	return buf, nil
}

func containsNUL(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] == 0 {
			return true
		}
	}
	return false
}
