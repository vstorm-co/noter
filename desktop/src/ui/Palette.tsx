import { useEffect, useMemo, useRef, useState } from "preact/hooks";
import type { NoteSummary } from "../api/types";
import { tr } from "../i18n";
import { type AppModel, keys } from "../model/app";
import { contains, folderOf } from "../text";
import { Icon, type IconName } from "./icons";
import { Field } from "./parts";

type Item = { id: string; title: string; detail: string; icon: IconName; run: () => void };

/** Notes and actions in one list. */
export function Palette({ app }: { app: AppModel }) {
  const [query, setQuery] = useState("");
  const [found, setFound] = useState<NoteSummary[]>([]);
  const [selected, setSelected] = useState(0);
  const list = useRef<HTMLDivElement>(null);
  useEffect(() => {
    let current = true;
    setSelected(0);
    if (!query.trim()) setFound([]);
    else void app.attempt(() => app.api.search(query, 30)).then((notes) => { if (current && notes) setFound(notes); });
    return () => { current = false; };
  }, [query]);
  useEffect(() => { list.current?.children[selected]?.scrollIntoView({ block: "nearest" }); }, [selected]);

  const items = useMemo((): Item[] => {
    const name = query.trim();
    const create: Item = { id: "new", title: name ? tr("Create “{0}”", name) : tr("New Note"), detail: name ? "" : keys("Mod+N"), icon: "write", run: () => void app.create(name || undefined) };
    const actions: Item[] = [
      { id: "today", title: tr("Today"), detail: "", icon: "today", run: () => app.go({ kind: "today" }) },
      { id: "trash", title: tr("Trash"), detail: "", icon: "trash", run: () => app.go({ kind: "trash" }) },
      { id: "settings", title: tr("Settings"), detail: keys("Mod+,"), icon: "settings", run: () => app.go({ kind: "settings" }) },
      ...(app.note.value ? [{ id: "history", title: tr("Version history"), detail: "", icon: "history", run: () => { app.history.value = true; } } satisfies Item] : []),
      ...app.lists.value.templates.map((template): Item => ({
        id: template.path, title: tr("New: {0}", template.title), detail: tr("template"), icon: "template", run: () => void app.create(name || template.title, template.path),
      })),
    ];
    const notes = (name ? found : app.notes.value.slice(0, 6)).map((note): Item => ({
      id: note.path, title: note.title, detail: folderOf(note.path), icon: note.board ? "board" : "note", run: () => void app.show(note.path),
    }));
    return name ? [...actions.filter((action) => contains(action.title, name)), ...notes, create] : [...notes, create, ...actions];
  }, [query, found, app.lists.value]);

  const close = (): void => { app.palette.value = false; };
  const run = (item: Item | undefined): void => {
    if (!item) return;
    close();
    item.run();
  };
  const cancel = (): void => { close(); app.editor?.focus(); };
  return (
    <div class="cover shade" onPointerDown={(event) => { if (event.target === event.currentTarget) cancel(); }}>
      <div class="palette floating" role="dialog" aria-label={tr("Search")}>
        <label class="palette-field">
          <Icon name="search" size={18} />
          <Field
            focused value={query} placeholder={tr("Search notes and commands")} aria-label={tr("Search notes and commands")} role="combobox" aria-expanded aria-controls="palette-list"
            aria-activedescendant={`palette-${selected}`} onInput={setQuery} onEnter={() => run(items[selected])} onEscape={cancel}
            onKeyDown={(event) => {
              const step = event.key === "ArrowDown" ? 1 : event.key === "ArrowUp" ? -1 : 0;
              if (step === 0) return;
              event.preventDefault();
              setSelected(Math.min(Math.max(selected + step, 0), items.length - 1));
            }}
          />
        </label>
        <div class="palette-list" id="palette-list" role="listbox" ref={list}>
          {items.map((item, at) => (
            <button type="button" key={item.id} id={`palette-${at}`} role="option" tabIndex={-1} aria-selected={at === selected} onPointerMove={() => setSelected(at)} onClick={() => run(item)}>
              <Icon name={item.icon} size={16} /><span class="name">{item.title}</span><small>{item.detail}</small>
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}
