// SPDX-License-Identifier: LGPL-2.1-or-later
    // Folio extension. Preserve the exact legacy bytes until all ZIP names
    // have been sampled. Use the engine's validated Unicode path otherwise.
    case 0x10001:
    {
      if (item.IsUtf8()) break;
      bool unicode = false;
      FOR_VECTOR (i, extra.SubBlocks)
      {
        const CExtraSubBlock &block = extra.SubBlocks[i];
        if (block.ID == NFileHeader::NExtraID::kIzUnicodeName)
        {
          unicode = block.CheckIzUnicode(item.Name);
          break;
        }
      }
      if (!unicode)
      {
        prop.bstrVal = ::SysAllocStringByteLen(item.Name.Ptr(), item.Name.Len());
        if (!prop.bstrVal) return E_OUTOFMEMORY;
        prop.vt = VT_BSTR;
      }
      break;
    }
