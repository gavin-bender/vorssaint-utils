// SPDX-License-Identifier: GPL-3.0-or-later
"use strict";

const message = document.querySelector("#message");
// HTML in a reply is text, never markup. Link and image destinations are also checked below.
const markdown = globalThis.markdownit?.({ html: false, linkify: true, breaks: true });

function webURL(value) {
    try {
        const url = new URL(value);
        if (["https:", "http:"].includes(url.protocol) && url.hostname && !url.username && !url.password) return url;
    } catch { /* Relative URLs have no chat workspace. */ }
    return null;
}

function formula(part) {
    const equation = document.createElement("span");
    try {
        if (!globalThis.katex || part.text.length > 8192) return document.createTextNode(part.source);
        katex.render(part.text, equation, {
            displayMode: part.kind === "display", output: "htmlAndMathml", trust: false,
            throwOnError: true, maxExpand: 500, maxSize: 20
        });
        return equation;
    } catch {
        return document.createTextNode(part.source);
    }
}

function remoteImage(url, alt) {
    const container = document.createElement("span");
    if (!url || url.protocol !== "https:") {
        container.textContent = alt || "Image preview unavailable";
        return container;
    }
    container.className = "remote-image";
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = alt ? `Load image: ${alt} (${url.hostname})` : `Load image from ${url.hostname}`;
    const link = document.createElement("a");
    link.textContent = "Open image in browser";
    link.href = url.href;
    button.addEventListener("click", () => {
        const image = document.createElement("img");
        image.alt = alt;
        image.referrerPolicy = "no-referrer";
        image.addEventListener("error", () => { container.replaceChildren("Could not load image. ", link); }, { once: true });
        container.replaceChildren(image);
        image.src = url.href;
    }, { once: true });
    container.append(button);
    return container;
}

function styleBeaconMessage(color, accent, background) {
    document.documentElement.style.backgroundColor = background;
    message.style.color = color;
    message.style.setProperty("--link-color", accent);
}

function renderBeaconMessage(parts, color, accent, inlineImages, background) {
    if (!markdown) throw new Error("The bundled Markdown renderer is unavailable");
    const original = parts.map(part => part.source).join("");
    const equations = [];
    // Mark math before Markdown consumes its backslashes and punctuation. Choose a token
    // that cannot collide with the message and survives Markdown's URL normalization.
    let prefix;
    do { prefix = `beaconmath${Math.random().toString(36).slice(2)}q`; } while (original.toLowerCase().includes(prefix));
    const marker = new RegExp(`${prefix}(\\d+)q`, "g");
    const restore = value => value.replaceAll(marker, (match, index) => equations[Number(index)]?.source ?? match);
    const source = parts.map(part => {
        if (part.kind === "text") return part.text;
        const token = `${prefix}${equations.length}q`;
        equations.push(part);
        return token;
    }).join("");

    // Template contents are inert. Remove image sources before attaching anything to the page.
    const template = document.createElement("template");
    template.innerHTML = markdown.render(source);
    const content = template.content;
    for (const image of content.querySelectorAll("img")) {
        image.replaceWith(remoteImage(webURL(restore(image.getAttribute("src") ?? "")), restore(image.alt)));
    }
    for (const link of content.querySelectorAll("a")) {
        const url = webURL(restore(link.getAttribute("href") ?? ""));
        if (url) link.href = url.href;
        else link.removeAttribute("href");
        if (link.title) link.title = restore(link.title);
    }
    if (equations.length) {
        const walker = document.createTreeWalker(content, NodeFilter.SHOW_TEXT);
        const nodes = [];
        while (walker.nextNode()) nodes.push(walker.currentNode);
        for (const node of nodes) {
            const matches = [...node.data.matchAll(marker)];
            if (!matches.length) continue;
            if (node.parentElement?.closest("code, button")) {
                node.data = restore(node.data);
                continue;
            }
            const replacement = document.createDocumentFragment();
            let offset = 0;
            for (const match of matches) {
                replacement.append(node.data.slice(offset, match.index), formula(equations[Number(match[1])]));
                offset = match.index + match[0].length;
            }
            replacement.append(node.data.slice(offset));
            node.replaceWith(replacement);
        }
    }

    for (const source of inlineImages) {
        // Swift verifies raster content and enforces decode limits before it gets here.
        if (!/^data:image\/(?:png|jpeg|gif|webp);base64,/.test(source)) continue;
        const image = document.createElement("img");
        image.className = "tool-image";
        image.alt = "Image returned by a Codex tool";
        image.src = source;
        content.append(image);
    }
    styleBeaconMessage(color, accent, background);
    message.replaceChildren(content);
}

new ResizeObserver(() => {
    const height = Math.ceil(message.getBoundingClientRect().height);
    if (height > 0) window.webkit?.messageHandlers.beaconChatHeight?.postMessage(height);
}).observe(message);
