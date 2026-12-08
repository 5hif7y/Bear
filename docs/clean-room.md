# Clean-room rules

Bear reimplements an **interface**: the files, command line and exit codes through which an
editor talked to an external baker. Bear does not reimplement anybody's code. These rules keep it
that way.

1. **No proprietary code in this repository.** That covers decompiled code, disassembly listings
   and code copied from any SDK, game or tool. The same applies to near-verbatim paraphrases of
   them.
2. **The specification describes behaviour, in our own words.** Write what a host writes,
   runs and reads, and how a renderer must answer it. Do not write how a particular binary is
   built inside. Do not cite addresses or function names from proprietary binaries here.
3. **Names that are part of the contract are facts.** File names, XML element and attribute
   names, command-line tokens and exit codes are needed for interoperability, and they are
   recorded as they are.
4. **Mark how each fact is known:**
   - **observed**: seen in a client's behaviour or data;
   - **inferred**: deduced;
   - **unknown**.

   Do not upgrade an *inferred* item without new evidence.
5. **No proprietary assets.** That includes the original renderer, its templates and scripts,
   licence files and game content. Tests use scenes we make ourselves.
6. **Trademarks are used only descriptively** ("compatible with Beast job files").
