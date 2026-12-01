//go:build linux && !android

package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/kafeifei/xdial/core/linuxdesktop"
)

const defaultSocket = "/run/xdial-service/control.sock"

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(args []string) error {
	flags := flag.NewFlagSet("xdial-desktop", flag.ContinueOnError)
	flags.SetOutput(os.Stderr)
	socket := flags.String("socket", defaultSocket, "installed control socket")
	dirFlag := flags.String("configuration", "", "shared configuration directory")
	flags.Usage = func() {
		fmt.Fprintf(flags.Output(), "Usage: xdial-desktop [--socket PATH] [--configuration DIR] <ui|probe|status|connect|disconnect|switch|import>\n")
	}
	if err := flags.Parse(args); err != nil {
		return err
	}
	dir, err := configurationDir(*dirFlag)
	if err != nil {
		return err
	}
	command := "ui"
	rest := flags.Args()
	if len(rest) > 0 {
		command = rest[0]
		rest = rest[1:]
	}
	switch command {
	case "ui":
		if len(rest) != 0 {
			return fmt.Errorf("unexpected argument")
		}
		return runUI(dir, *socket)
	case "probe":
		if len(rest) != 0 {
			return fmt.Errorf("unexpected argument")
		}
		return runProbe()
	case "status", "connect", "disconnect":
		if len(rest) != 0 {
			return fmt.Errorf("unexpected argument")
		}
		return runCommand(dir, *socket, command, "")
	case "switch":
		inner := flag.NewFlagSet("switch", flag.ContinueOnError)
		scene := inner.String("scenario", "", "scenario id")
		if err = inner.Parse(rest); err != nil {
			return err
		}
		if inner.NArg() != 0 || *scene == "" {
			return fmt.Errorf("switch requires --scenario")
		}
		return runCommand(dir, *socket, command, *scene)
	case "import":
		inner := flag.NewFlagSet("import", flag.ContinueOnError)
		name := inner.String("name", "", "source name")
		if err = inner.Parse(rest); err != nil {
			return err
		}
		if inner.NArg() != 1 {
			return fmt.Errorf("import requires a file")
		}
		return runImport(dir, *socket, inner.Arg(0), *name)
	default:
		return fmt.Errorf("unknown command")
	}
}

func configurationDir(flagValue string) (string, error) {
	if flagValue != "" {
		return flagValue, nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".xdial", "configuration"), nil
}

func runCommand(dir, socket, command, scenario string) error {
	store, err := linuxdesktop.Load(dir, linuxdesktop.Keyring{})
	if err != nil {
		return err
	}
	controller := linuxdesktop.New(store, linuxdesktop.ServiceClient{Socket: socket, ServerUID: 0})
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	var view linuxdesktop.View
	switch command {
	case "status":
		view = controller.Snapshot(ctx)
	case "connect":
		view, err = controller.Connect(ctx)
	case "disconnect":
		view, err = controller.Disconnect(ctx)
	case "switch":
		view, err = controller.SelectScenario(ctx, scenario)
	}
	printView(view)
	return err
}

func runImport(dir, socket, path, name string) error {
	raw, err := linuxdesktop.ReadUserFile(path)
	if err != nil {
		return err
	}
	if name == "" {
		name = filepath.Base(path)
	}
	store, err := linuxdesktop.LoadOrCreate(dir, linuxdesktop.Keyring{})
	if err != nil {
		return err
	}
	controller := linuxdesktop.New(store, linuxdesktop.ServiceClient{Socket: socket, ServerUID: 0})
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	view, err := controller.Import(ctx, string(raw), name)
	printView(view)
	return err
}

func printView(view linuxdesktop.View) {
	fmt.Printf("%s\n", view.StatusText())
	if view.Code != "" && view.Code != "ok" {
		fmt.Printf("%s\n", view.Code)
		if text := linuxdesktop.Explain(view.Code); text != "" {
			fmt.Printf("%s\n", text)
		}
	}
	for _, scene := range view.Scenarios {
		mark := " "
		if scene.Active {
			mark = "*"
		}
		fmt.Printf("%s %s %s\n", mark, scene.ID, scene.Name)
	}
}
