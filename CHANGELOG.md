# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.03] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, The guide, Channels, Reminders and printing and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.02] - 2026-12-26

### Fixed
- If the Freeview channel list can't be updated or read, or a saved Sky listings file can't be read, the app now writes why in its log instead of saying nothing. Nothing on screen changes.

### Changed
- Tidied the code: the few places where the app deliberately lets a small problem pass (for example when Windows has no light/dark setting to read) now say why (now including old listings files and channel logos). Nothing you see changes.
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out from the page. The dark look is unchanged.

## [1.01] - 2026-12-04

### Changed
- Help names Show in the guide and Tick all / Untick all of these.

## [1.00] - 2026-12-02
First release.

### Added
- A week of free UK TV listings: Freeview and Freesat channels from the Freeview-EPG project, and any Sky channels you tick from the guide on Sky's website.
- Channel grid with a now line, drag and wheel scrolling, zoom, day buttons, Now and a time of day.
- Now and next for every channel, with time left.
- Search across the week by title, or by what a programme is about too, with Clear.
- Programme details with series and episode, new, rating, subtitles, a picture for Sky programmes and Other showings.
- Freeview or Sky, asked for on the first start and swapped any time with the Your TV button: Freeview's channels, order and numbers, or Sky's (with Sky's own channels to add).
- Your region (20 TV regions), asked for at the same time and changed with Your TV: shows your local BBC One, ITV1, STV or UTV and Channel 4 (and the Welsh and Scottish channels) in the usual places at the top, London's until you choose.
- Channels window: tick the channels you want, Sky channels on a tab of their own, find, kinds, Tick all and Untick all.
- Favourite channels that come first, and Show to narrow the guide to favourites, films, sport, news, kids and more.
- Reminders for one showing or every showing, popping up a chosen number of minutes before while the guide is open; a Reminders tab with Remove.
- Print a day's listings for favourites or all your channels, or save them as a web page.
- Listings kept on the PC so the guide opens straight away and works offline; refreshes itself every eight hours.
- Remembers the window's size and place; light and dark looks (or follow Windows), Help and an About box.
