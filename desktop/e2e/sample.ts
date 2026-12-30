/// Notes for tests and pictures: a small folder that uses most of what Noter can show.

const day = (adding: number): string => {
  const date = new Date();
  const at = new Date(date.getFullYear(), date.getMonth(), date.getDate() + adding, 12);
  return `${at.getFullYear()}-${String(at.getMonth() + 1).padStart(2, "0")}-${String(at.getDate()).padStart(2, "0")}`;
};

export const sample = (): Record<string, string> => ({
  "Trip to Lisbon.md": `---
created: ${day(-9)}
tags: [travel, family]
status: planning
---
Four days in **early spring**, with one slow morning. The list below is what still has to happen; ideas live in [[Places to see]].

## Before we go

- [x] Book the flights ✅ ${day(-3)}
- [ ] Reserve the flat in Alfama 📅 ${day(0)} 🕒 15:00
- [ ] Ask Marta about the tram pass ⏫ 📅 ${day(1)}
    - she was there in October
    - check if it covers the *funicular*
- [ ] Renew the travel insurance 🔁 every year 📅 ${day(5)}

> [!note] Weather
> March can be ==windy by the river==, so pack a light jacket.

## Plan

1. Walk through Alfama before it gets busy
2. Lunch near the market, see https://example.com
3. Sunset at the viewpoint

### Numbers

| Item | Cost |
|------|------|
| Flat | 420  |

\`\`\`
total = 420 + 4 * 65
\`\`\`

Inline \`code\` and a #travel tag.
`,
  "Places to see.md": "---\ntags: [travel]\n---\nCollected from friends, for [[Trip to Lisbon]].\n\n- Miradouro da Graça\n- LX Factory\n- The tile museum\n",
  "Tasks.md": `- [ ] Send the offer 📅 ${day(0)}\n- [ ] Pay the invoice for hosting 📅 ${day(-2)}\n- [ ] Call the dentist 📅 ${day(1)} 🕒 9:30\n`,
  "Work/Weekly review.md": "---\ntags: [work, review]\n---\nWhat went well, what did not, and one thing to change next week.\n\n## Wins\n\n- Shipped the new editor\n",
  "Work/Interview notes.md": "Three questions worth asking everyone:\n\n1. What did you change your mind about?\n2. What do you read?\n3. What would you remove?\n",
  "Reading list.md": "---\ntags: [books]\n---\n- [ ] The Design of Everyday Things\n- [x] A Philosophy of Software Design\n",
  "Recipes/Bread.md": "Flour, water, salt and time.\n\n- 500 g flour\n- 350 g water\n- 10 g salt\n",
  "templates/Meeting.md": "---\ntags: [meeting]\n---\n## Agenda\n\n## Decisions\n",
  "Website.md": `---

kanban-plugin: board

---

## To do

- [ ] Write the page about [[Trip to Lisbon|the trip]] 📅 ${day(2)} #content
- [ ] Choose photographs ⏫
- [ ] Check the forms on a phone
\t- [x] contact
\t- [ ] newsletter

## In progress

- [ ] New front page 📅 ${day(0)}
\tShorter text, one large picture.

## Done

**Complete**
- [x] Move the domain
- [x] Set up backups
`,
});
