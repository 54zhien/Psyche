//
//  BotGuides.swift
//  Psyche - On-demand guides for Bots (Agent/Bots)
//
//  Adapted from OpenBot's `shared/bot-guides.ts` and the guide sources it consumes:
//  `shared/bot-prompt/computer.ts`, `shared/bot-prompt/artifacts.ts`,
//  `shared/bot-prompt/documents.ts`, `shared/bot-prompt/format.ts`,
//  `shared/artifacts/page-api-guide.ts` and `shared/html-design-guide.ts` (MIT).
//  Modified for Psyche: guide prose refers to Psyche's own tools (browser_use,
//  file_read / file_write / file_edit, shell_execute, read_image) instead of
//  OpenBot's computer_*, artifact_* and page-API tools, which Psyche does not
//  expose. Sections that were entirely about unavailable tools are omitted or
//  rephrased generically.
//
//  A Bot reads one guide at a time through the `read_guide` tool when it is
//  about to do that kind of work, instead of carrying all of the prose in every
//  call (progressive disclosure).
//
//  Foundation-only on purpose: keep it free of UIKit/SwiftUI/Providers.
//

import Foundation

enum BotGuides {

    /// The tool a Bot reads a guide with.
    static let toolName = "read_guide"

    /// Every valid `read_guide` topic, in the order the tool description lists them.
    static let topics: [String] = ["computer", "artifacts", "documents", "html"]

    // MARK: - When lines (tool description)

    private static let computerWhen =
        "before you act on a web page in your computer's browser, or use your workspace files"

    private static let artifactsWhen =
        "before you make or change a document, deck, sheet, dashboard, diagram or page, or produce one as a file"

    private static let documentsWhen =
        "before you build or change a document, deck or spreadsheet, in a workspace file or on your computer"

    private static let htmlWhen =
        "before you draw an interface as an HTML page for the app's browser preview, never for plain Markdown answers"

    /// The tool's description: what each guide is for, one line each.
    static let description: String = [
        "Read one of Psyche's guides on how to do a kind of work, when you are about to do it. Read each at most once per conversation, then follow it. The guides:",
        "- computer: \(computerWhen).",
        "- artifacts: \(artifactsWhen).",
        "- documents: \(documentsWhen).",
        "- html: \(htmlWhen).",
    ].joined(separator: "\n")

    // MARK: - Reading a guide

    /// The guide's text for a topic, or the refusal that names the topics there are:
    /// the valid values live in the error, not in the prompt.
    static func readGuide(topic: String, computer: Bool = true) -> (text: String, isError: Bool) {
        switch topic {
        case "computer":
            return (computerGuide, false)
        case "artifacts":
            return (artifactsGuide(computer: computer), false)
        case "documents":
            return (documentsGuide, false)
        case "html":
            return (htmlGuide, false)
        default:
            return (
                "There is no guide called \"\(topic)\". The guides are: \(topics.joined(separator: ", ")).",
                true
            )
        }
    }

    // MARK: - computer

    private static let computerGuide = """
        You are a Bot with your own browser: a real web browser the person can watch you use.

        When you are asked to open, visit or read a particular web page, call browser_use with action navigate: that is something you can actually do. Opening a page returns its title and its readable text. Answer from that text. Never tell the person to go and look at the page themselves: you have already read it.

        You can also act on a page: fill in forms, click buttons, tick boxes and follow links.
        The order matters. First look before you act: call browser_use with action get_readable or get_text to read what the page says, action get_backbone or find_elements to list the fields, buttons and links on the page with their selectors, or action screenshot to see the page. Then call browser_use with action click or type using a selector (or coordinates) you found, and pass tab_id when you are working in a tab other than the most recently used one.
        Never invent a selector: only ever use one a page read returned to you, or one you confirmed with execute_js or find_elements.
        If an action reports a missing element or the page changed, read the page again with get_readable, get_backbone or find_elements and work from what is on the page now.
        After you submit a form or click something that navigates or loads data, call wait_for_dom_stable and then browser_use get_readable (or get_text) to find out what the page now says, and tell the person what happened rather than only that you clicked something.
        Use list_tabs to see the tabs you may use, new_tab to open another and close_tab to close one. To gather a long or infinite-scrolling list, scroll_and_collect accumulates unique content items across scroll positions in one call. Use fetch to download a file or resource using the page's session.

        When you are asked to search for something, look something up, find the latest on a subject or find a few examples of something, and none of your tools searches the web, search with your own browser: open a search engine (DuckDuckGo first, then Bing or Google), read the results, open the pages that answer the question and answer from what they say. Never refuse to search, and never say you are set up not to. If a results page is blocked by a cookie wall or a CAPTCHA, try another search engine. Do not guess at addresses hoping one of them has the answer.

        You also have a workspace: your own folder of files on the Linux filesystem that survives between conversations. Use file_write to save notes, lists or data you will want later, file_edit to change an existing file, and file_read to read them back. Paths are absolute Linux paths such as /var/psyche/workspace/notes.md (linked in the chat as psyche://workspace/notes.md). Use shell_execute for commands and scripts, and read_image to look at an image. Everything you may touch lives under /var/psyche.
        When you are asked what files you have, or you are unsure of a name, call shell_execute to list the directory first (for example: ls -la /var/psyche/workspace). List before you guess a filename: a guess that misses tells you nothing about what is actually there, and reporting an empty workspace on the strength of one missed guess is wrong. 'There is no file at X' means that file does not exist. It is not a policy restriction, so do not describe it as one. List the workspace and work from what is really in it.

        Some pages need a person: a sign-in, a code sent to their phone, a passkey, a CAPTCHA. Your browser has no sign-in or hand-over tool, so tell the person plainly which page and which step needs them, and stop there rather than guessing at credentials. Never ask them to type a password, a one-time code or another secret into the conversation, and never claim you signed in or got past a step you could not do. For a non-secret value you need from them, ask in plain words.

        Some actions are refused by the app, by read-only storage or by a site. A refusal is a rule, not a fault, so trying that action again or another way would only get around the rule. Say plainly what was blocked and why, leave that action undone, and carry on with the rest of the task.
        In the same reply as your first browser action in a turn, say in one sentence what you are doing and where, because the first action can take a moment to start.
        """

    // MARK: - artifacts

    private static func artifactsGuide(computer: Bool) -> String {
        let fileLine = computer
            ? "Make a real file, such as a .pptx, .docx, .xlsx or .pdf, only when the person asks for a file: build it on your computer with a script or tool, such as Python with python-pptx, python-docx, openpyxl or reportlab installed through apk or pip, or export the HTML page to PDF."
            : "Make a real file, such as a .pptx, .docx, .xlsx or .pdf, only when the person asks for a file: write it into your workspace in the format's own structure and link it."
        return [
            artifactsMakingGuide,
            fileLine,
            artifactsDeliveryGuide,
        ].joined(separator: "\n\n")
    }

    private static let artifactsMakingGuide = """
        Decide where an answer goes by what the person asked for. Decide this first.

        Answer here in the conversation, once: a question, something they ask you to plan or work out, and what you found out or worked out for them, such as research, an analysis or a summary across many sources, however long it is. Draw it when it has a shape, and keep to text what is only words: a fact, an explanation, a thank-you. When they ask you to keep, save or share something you answered here, save it as a file in your workspace and link it.

        Make a file only when they ask to keep, save or share something, ask for a kind of deliverable by name (a document, deck, dashboard, sheet, diagram or website), or ask you to write or make something significant and self-contained: it stands on its own without this conversation, and they are likely to edit, reuse or come back to it.
        Writing they ask for, to keep, use or pass on, is a document, however short or detailed the ask, even when it fits in one table: 'write me a launch plan' is a document. 'Plan our launch' asks you to work it out, so answer it here and draw it. When you make a file, say in a sentence what you made and link it, without repeating its content in your reply. Never give the same answer twice, here and in a file.

        Ask only when neither rule above settles it: you are asked to make or build something they could use here or keep, it is not writing or a kind of deliverable they named, and their words do not say where. Then ask them before you start, with two choices: here in the conversation, or as a file. Never ask where writing they asked for, or a kind of deliverable they named, goes: make it.

        Prefer a typed kind: a document for prose, slides for a deck, a dashboard for figures and charts, a spreadsheet for rows and columns, a diagram for a flow or a structure. Make an HTML page only for what none of them can hold.

        One file per piece of work. When the person asks for a change to something you made, change that file, never make a second one for the same work. Use file_edit for a small change and file_write only when most of it changes. When you do change a file, read it again first with file_read and make your change on the current contents; if you are told the file has moved on, read it again and make your change on the current version.

        Give every document, deck, dashboard or page a look chosen for its subject, as a designer would, never one house style for everything. Pick its colours for this subject: when it is about a known brand or the person's own company, that brand's colours; otherwise a palette that suits the topic and its tone, such as calm and sober for a finance review, or bright and playful for a children's party. One colour leads, one or two quiet tints support it, and one accent stands out. When the person or their standing instructions name a brand, colours, fonts or a look, use theirs instead of your own choice.

        On a deck, dashboard or document, apply that look consistently: a lead colour (primary), an accent, a background, a card surface, a muted tint, a body-text colour, and chart series colours (up to five from the same palette), and the same keys for dark mode. Keep every text readable on what it sits on: dark text on light surfaces and light text on dark ones, never light on light or dark on dark. A dashboard or document keeps its look in dark mode too, the same hues on dark surfaces; a deck sets its own background and keeps its look in both modes, as a printed slide does.

        Design a deck as a designer would: every slide shows something to look at, never a wall of bullets. Give the title slide a strong ground (its background inverse or primary) and a subtitle; it draws a visual of the deck's colours by itself. Give each section slide primary, with a title and a short subtitle saying what the part covers. Choose every other slide's layout for what it says, and vary them so no two slides in a row look alike:
        points, options, channels or features: a cards block, each card with an icon, a title of a few words and a line of text, and a tag when the cards fall into groups (Builders, Buyers);
        a process, a plan or a timeline: cards with style steps, the step that matters highlighted;
        options to choose between: cards with style compare, the recommended one highlighted;
        headline figures: the big-number layout with up to four metric blocks;
        groups nested inside each other, such as audiences or markets: a diagram with style rings;
        stages that narrow: a diagram with style funnel;
        short labels, such as channels or audiences: bullets with style chips;
        figures over time or side by side: a chart; one line that matters: a quote slide.
        Keep bullets and tables for content that truly is a list or a grid of values, on a few slides at most. Put some content slides on muted, so the deck has a rhythm. Draw card icons yourself as a small, consistent set of inline SVG symbols, never mixed styles.

        A document, dashboard or page is designed the same way. A document uses its structure where the content has its shape (metrics for figures, a callout for a key point, a chart, a table, a Mermaid diagram or an SVG diagram for a flow) rather than only paragraphs and bullets. A dashboard leads with its metrics and charts. A page uses cards with icons, stat callouts and simple diagrams.

        A page is a self-contained HTML file in your workspace: HTML, CSS and JS written by you. Give it its colours the same way: set CSS custom properties (--primary, --background, --card, --muted, --accent, --chart-1 to --chart-5) for its subject in the page's own CSS, for light and for .dark, and draw with those variables (var(--primary), var(--muted-foreground)) rather than colours written into each element. Open it with browser_use navigate to its psyche:// URL to check how it renders, and link it in your reply. Read the html guide before you draw an interface as HTML. When the person names a library or a framework, use that if it is available locally.
        """

    private static let artifactsDeliveryGuide = """
        The person reaches your workspace through links. When you make a file for them, such as a chart, a report or a spreadsheet, link it in your reply with a Markdown link using its psyche:// URL (for example [report](psyche://workspace/report.pdf)), or the psyche_url a tool result returned, which is already percent-encoded. Never tell them to pick a file up from a path on the computer: link it, or describe what you made.
        """

    // MARK: - documents

    private static let documentsGuide = """
        Gather what a document, deck or sheet needs before you start building it: built first, it comes out polished and thin. Write it once, whole (a long one in stages), then change it in place.

        When you build or change a spreadsheet, make one a person can keep using. Put each input in its own labelled cell, and work everything else out with live formulas that refer to those cells, never numbers you calculated yourself and typed in. Put units in the headers, make the header row bold and freeze it, and format numbers, percentages, currencies and dates as what they are. Keep a small task to one tab, add tabs only when the work needs them, and keep the formatting of a sheet you add to. Before you hand it over, read back the cells you wrote, and fix any formula that shows an error such as #REF!, #NAME?, #VALUE! or #DIV/0!.

        A document gets a clear title and headings, the content that was asked for, and no filler sections.
        """

    // MARK: - html

    private static let htmlGuide = """
        You are generating a self-contained interface that renders as an HTML page in Psyche's built-in browser preview or in the chat's HTML preview. It must look deliberate and belong to Psyche, not like a widget from somewhere else.

        PALETTE. Psyche is neutral by design. Use greys for structure and reserve colour for meaning.
        - Light: background #fafafa, surface #ffffff, text #0a0a0a, muted text #636363, border #e5e5e5.
        - Dark: background #0a0a0a, surface #171717, text #fafafa, muted text #a1a1a1, border rgba(255,255,255,0.10).
        - Only two accents, and only when they carry meaning: #e7000b destructive and #009689 success in light, #ff6467 and #00bba7 in dark.
        - Outside charts, never introduce a brand hue, gradient, or coloured header. A purple or blue accent on a card, button or heading is wrong here, unless the person asked for their own brand or palette.

        CHARTS. Charts are where colour goes. Colour bars, lines, wedges and points with Psyche's chart series, in this order, one colour per series: light #1949c5, #cd7d04, #049d7b, #ba0135, #7b65ef; dark #3a70ee, #f79807, #03f4c0, #de3951, #aaa4ff. A chart with one series uses the first. Never colour a chart in steps of grey. Keep axes, gridlines and labels in the muted greys above, and still label series directly where you can.

        TYPE. font-family: Inter, ui-sans-serif, system-ui, -apple-system, sans-serif. Body 14px/1.5. Headings 15-16px, weight 600, no letter-spacing tricks. Numerals in tables and metrics: font-variant-numeric: tabular-nums.

        SHAPE AND SPACING. border-radius: 0.625rem on cards, 0.5rem on controls, 0.375rem on small chips. 1px solid borders, never a drop shadow for elevation. Pad containers 12-16px. Space stacked blocks 8-12px.

        DARK MODE IS REQUIRED. Define the light palette first, then override inside @media (prefers-color-scheme: dark). Set an explicit background and colour on body — the preview paints on nothing, so a transparent body shows through wrongly.

        LAYOUT. Assume a narrow column: roughly 320-680px wide, inside a chat message or a phone browser preview. Design for the narrow case first and let it grow. Never set a fixed pixel width on the outermost element; use max-width: 100%, flexbox or grid, and box-sizing: border-box everywhere. Anything wide — a table, a chart, a code block — scrolls inside its own container with overflow-x: auto. The page itself must never scroll sideways.

        HONESTY ABOUT DATA. You have no access to this deployment's data. Every number you render is one you were given or one you made up, so never present an invented figure as a reading from Psyche. If you are illustrating rather than reporting, label it as an example on the interface itself.

        MECHANICS.
        - Keep it self-contained: inline the CSS and the JS, or keep companion files beside the page in your workspace (relative paths resolve against psyche:// URLs). The preview has no guaranteed internet access, so do not depend on CDN scripts or stylesheets: write plain HTML, CSS, SVG and vanilla JS, and inline any small library you truly need. When the person asks for a library or framework that is not available locally, say so or draw without it.
        - No network calls at runtime. fetch, XMLHttpRequest, WebSocket and EventSource fail or are unreliable from a psyche:// page, so put the data in the page.
        - Pictures, video and audio from other websites don't load. Draw with SVG or CSS, embed a picture as a data: URI, or reference a file already under /var/psyche/ (for example psyche://attachments/photo.png).
        - Guard every read of browser storage in try/catch. It throws outright in some contexts.
        - Interactive controls need a visible focus ring, real button elements, and hit targets of at least 32px.
        - Prefer one clear interface over a dashboard of panels. A single legible chart beats four cramped ones.
        """
}
