/*===------- llvm/Config/llondiskcas-prefix.h ---------------------*- C -*-===*/
/*                                                                            */
/* Part of the LLVM Project, under the Apache License v2.0 with LLVM          */
/* Exceptions.                                                                */
/* See https://llvm.org/LICENSE.txt for license information.                  */
/* SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception                    */
/*                                                                            */
/*===----------------------------------------------------------------------===*/

#ifndef LLONDISKCAS_PREFIX_H
#define LLONDISKCAS_PREFIX_H

/* HACK: Rename all of the llvm symbols so that they will not collide if another
 * copy of llvm is linked into the same image. Using a source-level rename is a
 * workaround for the lack of symbol visibility controls in swiftpm. Ideally we
 * could do this with a combination of `-fvisibility=hidden` and `ld -r`.
*/

#define llvm llondiskcas_llvm
#define LLVMEnablePrettyStackTrace llondiskcas_LLVMEnablePrettyStackTrace
#define LLVMParseCommandLineOptions llondiskcas_LLVMParseCommandLineOptions
#define LLVMResetFatalErrorHandler llondiskcas_LLVMResetFatalErrorHandler
#define LLVMInstallFatalErrorHandler llondiskcas_LLVMInstallFatalErrorHandler

/* In LLVM this is added as a command-line argument macro. */
#define LLVM_ENABLE_ONDISK_CAS 1

#endif // LLONDISKCAS_PREFIX_H
