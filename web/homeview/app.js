"use strict";

const container = document.getElementById("recipe");
const present = value => typeof value === "string" && value.trim().length > 0;
const remoteURL = value => {
  try {
    const url = new URL(value);
    return ["http:", "https:"].includes(url.protocol) ? url.href : null;
  } catch { return null; }
};

// Data thumbnails are visible only; Safari recipe metadata gets HTTPS URLs.
const secureImageURL = value => {
  const url = remoteURL(value);
  return url?.startsWith("https:") ? url : null;
};
const visibleImageURL = value => secureImageURL(value)
  || (typeof value === "string" && value.length <= 24 * 1024 && /^data:image\/jpeg;base64,[A-Za-z0-9+/]+={0,2}$/.test(value) ? value : null);

function element(tag, text, className) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (className) node.className = className;
  return node;
}

function validate(payload) {
  if (!payload || payload.v !== 1 || !present(payload.t) || !Number.isInteger(payload.s) || payload.s < 1) throw Error("Invalid recipe");
  for (const key of ["d", "i", "u", "pt", "ct", "tt"]) {
    if (payload[key] !== undefined && !present(payload[key])) throw Error("Invalid field");
  }
  for (const key of ["g", "m"]) {
    if (!Array.isArray(payload[key]) || payload[key].length === 0) throw Error("Missing content");
    for (const group of payload[key]) {
      if (!group || (group.h !== undefined && !present(group.h)) || !Array.isArray(group.x) || !group.x.length || !group.x.every(present)) throw Error("Invalid group");
    }
  }
  return payload;
}

function jsonLD(payload) {
  const steps = lines => lines.map(text => ({ "@type": "HowToStep", text }));
  const recipe = {
    "@context": "https://schema.org", "@type": "Recipe", name: payload.t,
    recipeYield: `${payload.s} servings`,
    recipeIngredient: payload.g.flatMap(group => group.x),
    recipeInstructions: steps(payload.m.flatMap(group => group.x))
  };
  for (const [key, target] of [["d", "description"], ["pt", "prepTime"], ["ct", "cookTime"], ["tt", "totalTime"]]) {
    if (present(payload[key])) recipe[target] = payload[key];
  }
  if (secureImageURL(payload.i)) recipe.image = [secureImageURL(payload.i)];
  return recipe;
}

function duration(value) {
  const match = /^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$/.exec(value);
  if (!match) return value;
  return match.slice(1).map((number, index) => number ? `${number} ${["days", "hr", "min", "sec"][index]}` : "").filter(Boolean).join(" ");
}

function render(payload) {
  const article = element("article");
  if (visibleImageURL(payload.i)) {
    const figure = element("figure");
    const image = element("img", undefined, "hero");
    image.addEventListener("error", () => figure.remove(), { once: true });
    image.referrerPolicy = "no-referrer";
    image.src = visibleImageURL(payload.i);
    image.alt = payload.t;
    figure.append(image);
    article.append(figure);
  }
  article.append(element("h1", payload.t));
  if (present(payload.d)) article.append(element("p", payload.d));
  article.append(element("p", `Serves ${payload.s}`, "meta"));
  const times = [["pt", "Prep"], ["ct", "Cook"], ["tt", "Total"]]
    .filter(([key]) => present(payload[key])).map(([key, label]) => `${label}: ${duration(payload[key])}`);
  if (times.length) article.append(element("p", times.join(" · "), "meta"));
  for (const [key, title, tag] of [["g", "Ingredients", "ul"], ["m", "Method", "ol"]]) {
    const section = element("section");
    section.append(element("h2", title));
    for (const group of payload[key]) {
      if (present(group.h)) section.append(element("h3", group.h));
      const list = element(tag);
      group.x.forEach(line => list.append(element("li", line)));
      section.append(list);
    }
    article.append(section);
  }
  if (present(payload.u) && remoteURL(payload.u)) {
    const footer = element("footer");
    const source = element("a", "Source");
    source.href = payload.u;
    source.rel = "noreferrer";
    footer.append(source);
    article.append(footer);
  }
  container.replaceChildren(article);
  document.title = payload.t;
  const data = element("script");
  data.type = "application/ld+json";
  data.id = "recipe-data";
  data.textContent = JSON.stringify(jsonLD(payload));
  document.head.append(data);
  if (secureImageURL(payload.i)) {
    const meta = element("meta");
    meta.setAttribute("property", "og:image");
    meta.content = secureImageURL(payload.i);
    document.head.append(meta);
  }
}

function loadRecipe() {
  document.getElementById("recipe-data")?.remove();
  container.replaceChildren();
  document.title = "Recipe from Mise";
  if (!location.hash || location.hash === "#") {
    container.append(element("p", "This page shows a recipe sent from the Mise app. Open a recipe in Mise and choose Show on HomeView."));
    return;
  }
  try {
    const match = /^#(r|j)=([A-Za-z0-9_-]+)$/.exec(location.hash);
    if (!match || location.href.length > 60000) throw Error("Invalid link");
    const base64 = match[2].replace(/-/g, "+").replace(/_/g, "/");
    const bytes = Uint8Array.from(atob(base64), char => char.charCodeAt(0));
    const decoded = match[1] === "r" ? inflateRaw(bytes) : bytes;
    const text = new TextDecoder("utf-8", { fatal: true }).decode(decoded);
    render(validate(JSON.parse(text)));
  } catch {
    container.replaceChildren(element("p", "This link looks incomplete. Send it again from Mise."));
  }
}

addEventListener("hashchange", () => location.reload());
loadRecipe();
