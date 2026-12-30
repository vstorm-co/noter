import { useEffect, useRef, useState } from "preact/hooks";
import type { KnownProperty, NoteProperties, Property, PropertyKind } from "../api/types";
import { iso, label as dayLabel, parse } from "../days";
import { tr } from "../i18n";
import type { AppModel } from "../model/app";
import type { OpenNote } from "../model/note";
import { propertyIcon, propertyTitle } from "../model/properties";
import { contains } from "../text";
import { Icon } from "./icons";
import { type MenuItem, openMenu } from "./overlays";
import { Field, IconButton, MainButton, Pill, Switch } from "./parts";

const isTags = (property: Property): boolean => property.standard === "tags";
/** The lines between the `---`. */
const inside = (block: string): string => {
  const lines = block.split("\n").slice(1);
  const end = lines.findIndex((line) => /^(---|\.\.\.)\r?$/.test(line));
  return lines.slice(0, end < 0 ? undefined : end).join("\n");
};

/** The properties above a note: one quiet line, or a row for each while they are edited. */
export function Properties({ app, note }: { app: AppModel; note: OpenNote }) {
  const block = note.frontmatter.value;
  const [read, setRead] = useState<NoteProperties>({ properties: [], error: null });
  const [yaml, setYaml] = useState<string | null>(null);
  const [focus, setFocus] = useState<string | null>(null);
  const adding = app.addingProperty.value;
  const open = app.settings.value.propertiesOpen;
  useEffect(() => {
    let current = true;
    void app.api.readProperties(block).then((found) => { if (current) setRead(found); }, app.report);
    return () => { current = false; };
  }, [block]);

  if (yaml !== null) {
    const save = (): void => {
      const lines = yaml.trim();
      app.setProperties(note, lines ? `---\n${lines}\n---\n` : "");
      setYaml(null);
    };
    return (
      <div class="properties open yaml">
        <textarea value={yaml} rows={Math.max(yaml.split("\n").length + 1, 3)} spellcheck={false} aria-label={tr("Properties in YAML")} onInput={(event) => setYaml(event.currentTarget.value)} />
        <div class="buttons"><MainButton onClick={save}>{tr("Save")}</MainButton><MainButton quiet onClick={() => setYaml(null)}>{tr("Cancel")}</MainButton></div>
      </div>
    );
  }
  if (read.error) {
    return (
      <div class="properties broken">
        <p>{tr("These properties cannot be read: {0}", read.error)}</p>
        <MainButton quiet onClick={() => setYaml(inside(block))}>{tr("Edit as text")}</MainButton>
      </div>
    );
  }
  if (read.properties.length === 0 && !adding) return null;
  if (!open && !adding) return <Summary properties={read.properties} onOpen={() => app.set({ propertiesOpen: true })} />;

  const add = async (name: string | null): Promise<void> => {
    app.addingProperty.value = false;
    const wanted = name?.trim();
    if (!wanted) return;
    app.set({ propertiesOpen: true });
    if (!read.properties.some((property) => property.name === wanted)) {
      const kind = app.lists.value.knownProperties.find((known) => known.name === wanted)?.kind;
      let values = (await app.attempt(() => app.api.firstValue(note.path.value, wanted))) ?? [];
      if (values.length === 0) values = kind === "date" ? [iso()] : kind === "checkbox" ? ["false"] : [];
      await app.edit(note, { kind: "set", name: wanted, values, list: kind === "list" });
    }
    setFocus(wanted);
  };
  return (
    <div class="properties open">
      {read.properties.map((property) => <Row key={property.name} app={app} note={note} property={property} focused={focus === property.name} />)}
      {adding ? <NewProperty known={app.lists.value.knownProperties} taken={read.properties} onDone={(name) => void add(name)} /> : (
        <div class="property-actions">
          <button type="button" onClick={() => { app.addingProperty.value = true; }}><Icon name="add" size={13} />{tr("Add property")}</button>
          <span class="space" />
          <button type="button" onClick={() => setYaml(inside(block))}>{tr("Edit as text")}</button>
          <IconButton small icon="up" label={tr("Show in one line")} onClick={() => app.set({ propertiesOpen: false })} />
        </div>
      )}
    </div>
  );
}

function Summary({ properties, onOpen }: { properties: Property[]; onOpen: () => void }) {
  return (
    <button type="button" class="properties summary" title={tr("Edit properties")} aria-label={tr("Edit properties")} onClick={onOpen}>
      {properties.flatMap((property) => {
        const { name, kind, values, standard } = property;
        if (isTags(property)) return values.map((tag) => <Pill key={`#${tag}`} text={`#${tag}`} />);
        const value = values[0];
        if (!value || kind === "other") return [];
        const title = propertyTitle(name, standard);
        if (kind === "date") return [<span key={name}>{title} {dayLabel(value)}</span>];
        if (kind === "checkbox") return [<span key={name}><Icon name={value === "true" ? "boxDone" : "box"} size={13} /> {title}</span>];
        return [<Pill key={name} text={`${title}: ${values.join(", ")}`} />];
      })}
      {properties.every((property) => property.values.length === 0) && <span>{tr("Properties")}</span>}
      <Icon name="down" size={13} />
    </button>
  );
}

/** Values used in other notes, for writing the same thing the same way. */
function suggestions(app: AppModel, property: Property, typed: string): string[] {
  const { folders, knownProperties } = app.lists.value;
  const known = property.name === "template-for" ? folders : knownProperties.find((other) => other.name === (property.standard ?? property.name))?.values ?? [];
  const taken = new Set(property.values.map((value) => value.toLowerCase()));
  return known.filter((value) => !taken.has(value.toLowerCase()) && contains(value, typed)).slice(0, 8);
}

function Row({ app, note, property, focused }: { app: AppModel; note: OpenNote; property: Property; focused: boolean }) {
  const { name, kind, values, standard } = property;
  const title = propertyTitle(name, standard);
  const [rename, setRename] = useState<string | null>(null);
  const set = (next: string[], list = kind === "list"): void => void app.edit(note, { kind: "set", name, values: next, list });
  const renameTo = (to: string): void => {
    setRename(null);
    if (to.trim() && to.trim() !== name) void app.edit(note, { kind: "rename", name, to: to.trim() });
  };
  const change = (to: PropertyKind): void => {
    const text = values.join(", ");
    if (to === "list") set(text.split(",").map((part) => part.trim()).filter(Boolean), true);
    else if (to === "date") set([iso()], false);
    else if (to === "checkbox") set([text === "" || text === "false" ? "false" : "true"], false);
    else set([text], false);
  };
  const kinds = [["text", "Text"], ["list", "List"], ["date", "Date"], ["checkbox", "Checkbox"]] as const;
  const menu: MenuItem[] = [
    { title: tr("Rename"), run: () => setRename(name) },
    ...(standard && standard !== name ? [{ title: tr("Use the name “{0}”", standard), run: () => renameTo(standard) }] : []),
    ...(kind === "other" ? [] : [{ title: tr("Kind"), items: kinds.map(([to, text]) => ({ title: tr(text), checked: to === kind, run: () => change(to) })) }]),
    "line",
    { title: tr("Remove"), run: () => void app.edit(note, { kind: "remove", name }) },
  ];
  return (
    <div class="property" onContextMenu={(event) => { if (!(event.target instanceof HTMLInputElement)) openMenu(event, menu); }}>
      <div class="property-name" title={name}>
        <Icon name={propertyIcon(kind, standard)} size={14} />
        {rename === null ? <span>{title}</span>
          : <Field focused value={rename} aria-label={tr("Name of the property")} onInput={setRename} onEnter={() => renameTo(rename)} onEscape={() => setRename(null)} onBlur={() => setRename(null)} />}
      </div>
      <div class="property-value">
        {(kind === "text" || kind === "number" || kind === "list") && <Values app={app} property={property} title={title} focused={focused} set={set} />}
        {kind === "date" && <input type="date" value={values[0] ?? ""} aria-label={title} onChange={(event) => { if (parse(event.currentTarget.value)) set([event.currentTarget.value]); }} />}
        {kind === "checkbox" && <Switch label={title} on={values[0] === "true"} onChange={(on) => set([String(on)])} />}
        {kind === "other" && <pre>{values.join("\n")}</pre>}
      </div>
      <IconButton small icon="more" label={tr("Property actions")} onClick={(event) => openMenu(event, menu)} />
    </div>
  );
}

type ValuesProps = { app: AppModel; property: Property; title: string; focused: boolean; set: (values: string[]) => void };

/** One value, or a list of them with a place to write the next one. */
function Values({ app, property, title, focused, set }: ValuesProps) {
  const isList = property.kind === "list";
  const { values } = property;
  const [draft, setDraft] = useState(isList ? "" : values[0] ?? "");
  const [writing, setWriting] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  useEffect(() => { if (!isList) setDraft(values[0] ?? ""); }, [values.join("\n")]);
  const offered = writing ? suggestions(app, property, isList || draft !== values[0] ? draft : "") : [];
  const commit = (typed = draft): void => {
    const text = typed.trim();
    if (!isList) { if (text !== (values[0] ?? "")) set([text]); return; }
    setDraft("");
    const value = isTags(property) ? text.replace(/^#/, "").replaceAll(" ", "-") : text;
    if (value && !values.includes(value)) set([...values, value]);
  };
  const pick = (value: string): void => {
    if (!isList) setDraft(value);
    commit(value);
    input.current?.focus();
  };
  return (
    <>
      {isList && values.map((value) => (
        <button type="button" class="value" key={value} title={tr("Remove")} aria-label={tr("Remove {0}", value)} onClick={() => set(values.filter((other) => other !== value))}>
          {isTags(property) ? "#" : ""}{value}<Icon name="close" size={10} />
        </button>
      ))}
      <Field
        inputRef={input} focused={focused} value={draft} aria-label={title} placeholder={isList && values.length > 0 ? tr("Add") : tr("empty")}
        onInput={(text) => { if (isList && text.endsWith(",")) commit(text.slice(0, -1)); else setDraft(text); }}
        onEnter={() => commit()} onFocus={() => setWriting(true)} onBlur={() => { setWriting(false); commit(); }}
        onKeyDown={(event) => {
          if (event.key === "Tab" && !event.shiftKey && draft && offered[0]) { event.preventDefault(); pick(offered[0]); }
          if (event.key === "Backspace" && isList && !draft && values.length > 0) { event.preventDefault(); set(values.slice(0, -1)); }
        }}
      />
      {offered.length > 0 && (
        <div class="offered floating">
          {offered.map((value) => <button type="button" key={value} onMouseDown={(event) => { event.preventDefault(); pick(value); }}><Pill icon="add" text={value} /></button>)}
        </div>
      )}
    </>
  );
}

/** The name of a new property, with those already used in other notes. */
function NewProperty({ known, taken, onDone }: { known: KnownProperty[]; taken: Property[]; onDone: (name: string | null) => void }) {
  const [name, setName] = useState("");
  const used = new Set(taken.map((property) => property.standard ?? property.name));
  const offered = known.filter((other) => !used.has(other.name) && (contains(other.name, name) || contains(propertyTitle(other.name, null), name))).slice(0, 12);
  return (
    <div class="new-property">
      <div class="line-of">
        <Field
          focused value={name} placeholder={tr("Name of the property")} aria-label={tr("Name of the property")} onInput={setName}
          onEnter={() => onDone(name)} onEscape={() => onDone(null)}
          onKeyDown={(event) => { if (event.key === "Tab" && name && offered[0]) { event.preventDefault(); onDone(offered[0].name); } }}
        />
        <IconButton small icon="close" label={tr("Cancel")} onClick={() => onDone(null)} />
      </div>
      <div class="offered">
        {offered.map((other) => <button type="button" key={other.name} title={other.name} onClick={() => onDone(other.name)}><Pill icon={propertyIcon(other.kind, other.name)} text={propertyTitle(other.name, null)} /></button>)}
      </div>
    </div>
  );
}
