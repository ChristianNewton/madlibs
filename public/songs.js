// Mad lib songs, taken from the "Christmas Campus Pre-service" ProPresenter playlist.
// In a lyric, {n} is filled with the answer to prompt n (counting from 0).
// Slides play in the same order as ProPresenter: blank, prompts, blank, lyrics, blank.
window.SONGS = [
  {
    id: "deck",
    title: "Deck the Halls",
    prompts: [
      "Something you'd take to the beach",
      "Something you'd find in the Amazon rainforest",
      "Sound you'd make if you sat on a cactus",
      "How you'd feel after eating 10 of Santa's cookies",
      "Word to describe a dirty sock",
      "Something you'd wear to feel fancy",
      "Something that annoys you",
    ],
    lyrics: [
      "Deck the {0} with boughs of {1}",
      "Fa la la la la {2}",
      "'Tis the season to be {3}",
      "Fa la la la la {2}",
      "Don we now our {4} {5}",
      "Fa la la la la {2}",
      "Troll the ancient yuletide {6}",
      "Fa la la la la {2}",
    ],
  },
  {
    id: "frosty",
    title: "Frosty the Snowman",
    prompts: [
      "Pet's name",
      "Word to describe your best friend",
      "Least favorite food",
      "Favorite Christmas gift you've ever gotten",
      "Word to describe a mermaid",
      "Something you'd buy with $5",
      "Something you'd do if you had to fight a gingerbread man",
      "Whatever comes to mind when I say Disney",
      "Something that'd look funny with a mustache",
      "How you feel on Christmas morning",
      "Something that you can't do at a library",
      "Someone famous",
    ],
    lyrics: [
      "{0} the snowman",
      "Was a jolly, {1} soul",
      "With a corncob pipe and a {2} nose",
      "And two eyes made out of {3}",
      "{0} the snowman",
      "Was a {4} tale, they say",
      "He was made of {5},\nbut the children know",
      "How he came to {6} one day",
      "There must have been some {7}",
      "In that old top hat they found\nFor when they placed it on his {8}",
      "He began to dance around!",
      "{0} the snowman",
      "Was as {9} as he could be",
      "And the children say\nhe could laugh and {10}",
      "Just the same as you and {11}!",
    ],
  },
  {
    id: "grinch",
    title: "You're a Mean One, Mr. Grinch",
    prompts: [
      "Word to describe your sibling",
      "Who did you come with?",
      "Something you don't like cleaning up",
      "Gross thing",
      "Scary animal",
      "Who did you come with?",
      "Any kind of Christmas food",
      "What do you want for Christmas?",
      "Favorite color",
    ],
    lyrics: [
      "You're a {0} one, {1}",
      "You really are a {2}",
      "You're as cuddly as a {3}",
      "You're as charming as an {4},\n{5}",
      "You're a {6} with a {7},\n{8} peel",
    ],
  },
];

// Every song as one ordered list of slides, like the ProPresenter cues.
window.buildSlides = function (song) {
  const slides = [{ kind: "blank" }];
  song.prompts.forEach((p, i) => slides.push({ kind: "prompt", prompt: i, text: p }));
  slides.push({ kind: "blank" });
  song.lyrics.forEach((l) => slides.push({ kind: "lyric", text: l }));
  slides.push({ kind: "blank" });
  return slides;
};

// Draw one slide into an element. Used by the big screen and the leader's preview.
window.renderSlide = function (el, song, slide, answers) {
  el.textContent = "";
  el.className = "slide " + (slide ? slide.kind : "blank");
  if (!song || !slide || slide.kind === "blank") return;
  const ans = (answers && answers[song.id]) || [];
  const text = document.createElement("div");
  text.className = "slide-text";
  if (slide.kind === "prompt") {
    text.textContent = slide.text.toUpperCase();
    const a = (ans[slide.prompt] || "").trim();
    if (a) {
      const s = document.createElement("div");
      s.className = "slide-answer";
      s.textContent = a;
      text.appendChild(s);
    }
  } else {
    window.lyricParts(slide.text).forEach((p) => {
      if (p.t != null) {
        p.t.split("\n").forEach((line, i) => {
          if (i) text.appendChild(document.createElement("br"));
          text.appendChild(document.createTextNode(line));
        });
      } else {
        const s = document.createElement("span");
        const a = (ans[p.a] || "").trim();
        s.className = a ? "fill" : "fill empty";
        s.textContent = a || " ".repeat(10);
        text.appendChild(s);
      }
    });
  }
  el.appendChild(text);
  // Shrink long slides until they fit inside the 1920x1080 stage.
  let size = slide.kind === "prompt" ? 110 : 130;
  text.style.fontSize = size + "px";
  const maxW = 1920 - 280, maxH = 1080 - 240;
  while (size > 40 && (text.scrollHeight > maxH || text.scrollWidth > maxW)) {
    size -= 4;
    text.style.fontSize = size + "px";
  }
};

// Scale a 1920x1080 .stage to fill its parent, keeping 16:9.
window.fitStage = function (stage) {
  const box = stage.parentElement.getBoundingClientRect();
  const s = Math.min(box.width / 1920, box.height / 1080);
  stage.style.transform = `translate(${(box.width - 1920 * s) / 2}px, ${(box.height - 1080 * s) / 2}px) scale(${s})`;
};

// Split a lyric into text and answer pieces: [{t:"Deck the "}, {a:0}, ...]
window.lyricParts = function (text) {
  const parts = [];
  const re = /\{(\d+)\}/g;
  let last = 0, m;
  while ((m = re.exec(text))) {
    if (m.index > last) parts.push({ t: text.slice(last, m.index) });
    parts.push({ a: Number(m[1]) });
    last = re.lastIndex;
  }
  if (last < text.length) parts.push({ t: text.slice(last) });
  return parts;
};
