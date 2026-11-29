// Derived from Herdr's shipped "pane" mod (Apache License 2.0); modified. Notices: NOTICE.md of the starter's Herdr panels kit.
// A pane's header (pane, plus a "copy hc send" button), for layouts that frame their panes:
//   { "tab": "active", "pane": { "header": { "content": { "mod": "pane-plus" } } } }
// Shows the program's icon (the app's program table), the agent's name or
// the terminal's title, the folder, and the agent's status; buttons split, zoom and close
// this pane. Props from the app: { pane, terminal }. Click: focus the pane.

import { View, div, svg, image } from "gpui-kit";
import { h_flex } from "gpui-base";
import { panes, props, run, theme, home, terminals, exec, hc, notify } from "herdr";

function icon(p, size, color) {
  if (!p?.icon) return null;
  return p.tint ? svg(p.icon).size(size).flex_none().text_color(color) : image(p.icon).w(size).h(size).flex_none();
}

function folder(cwd) {
  if (!cwd) return "";
  const h = home();
  return cwd === h ? "~" : cwd.startsWith(h + "/") ? "~" + cwd.slice(h.length) : cwd;
}

// "hc send <machine>/<terminal> " on the clipboard, to hand another session this one's address.
// The terminal's name when it has one, else its address (t52): both stay valid while it runs.
// The machine goes first, because two machines run sessions of the same name (hd-supervisor):
// a remote terminal's address carries it (mrozo-gamer/t57); this computer's is its core name,
// and the bare name stays when hc cannot say it.
async function copySend(terminal) {
  const slash = terminal.indexOf("/");
  let machine = slash > 0 ? terminal.slice(0, slash) : "";
  if (!machine) {
    try { const s = await hc(["server", "status"]); machine = (s.code === 0 && JSON.parse(s.stdout).core?.name) || ""; } catch { machine = ""; }
  }
  const name = terminals().find(x => x.address === terminal)?.name || (slash > 0 ? terminal.slice(slash + 1) : terminal);
  const text = `hc send ${machine ? machine + "/" : ""}${name} `;
  const r = await exec("sh", ["-c", 'printf %s "$1" | pbcopy', "copy-send", text]);
  if (r.code === 0) notify({ title: "Copied", body: text, level: "success", timeout: 2500 });
  else notify({ title: "Cannot copy", body: (r.stderr || "").trim(), level: "error" });
}

export default class Pane extends View {
  init() { this.hovered = false; }

  me() {
    return panes().find((p) => p.pane === props()?.pane);
  }

  button(t, id, icon, command, args) {
    return div()
      .id(id)
      .p(3)
      .rounded(4)
      .text_color(t.dim)
      .hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click((_e, cx) => {
        cx.stop_propagation();
        run(command, args);
      })
      .child(svg(`mods/pane-plus/${icon}.svg`).size(14));
  }

  render(cx) {
    const t = theme();
    const p = this.me();
    if (!p) return div();
    const name = ((p.program?.agent || p.program?.shell) && p.program.name) || p.title || p.program?.name || "shell";
    const pic = icon(p.program, 14, t.dim);
    const st = p.status;
    const pane = p.pane;
    return h_flex()
      .id(`pane-head-${pane}`)
      .size_full()
      .px(10)
      .gap(8)
      .items_center()
      .bg(t.background)
      .border_b(1)
      .border_color(t.border)
      .text_size(12)
      .on_hover((hovered, cx) => { this.hovered = hovered; cx.notify(); })
      .on_click(() => run("pane.focus", { pane }))
      .when(Boolean(pic), (el) => el.child(pic))
      .child(div().flex_none().truncate().max_w(260).font_medium().text_color(t.foreground).child(name))
      .child(div().flex_1().truncate().text_color(t.dim).child(folder(p.cwd)))
      .when(st === "working", el => el.child(svg("mods/workspace-chrome/spinner.svg").size(12).flex_none().text_color(t.working).spin(900)))
      .when(st === "blocked", el => el.child(div().flex_none().px(6).h(18).flex().items_center().rounded(5).bg(t.blocked + "26").text_size(10.5).font_semibold().text_color(t.blocked).child("Needs you")))
      .when(st === "done", el => el.child(div().size(7).flex_none().rounded(4).bg(t.done)))
      .when(this.hovered && Boolean(p.terminal), el => el
        .child(div().id(`ph-s-${pane}`).p(3).rounded(4).text_color(t.dim).tooltip("Copy hc send")
          .hover((s) => s.bg(t.hover).text_color(t.foreground))
          .on_click((_e, cx) => { cx.stop_propagation(); copySend(p.terminal); })
          .child(svg("mods/pane-plus/message-circle.svg").size(14))))
      .when(this.hovered, el => el
        .child(this.button(t, `ph-r-${pane}`, "split-right", "pane.split", { direction: "right", pane }))
        .child(this.button(t, `ph-d-${pane}`, "split-down", "pane.split", { direction: "down", pane }))
        .child(this.button(t, `ph-z-${pane}`, p.zoomed ? "unzoom" : "zoom", "pane.zoom", { pane }))
        .child(this.button(t, `ph-x-${pane}`, "close", "pane.close", { pane })));
  }
}
